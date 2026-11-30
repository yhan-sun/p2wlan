package main

import (
	"errors"
	"io"
	"log"
	"net"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unicode/utf8"
)

// Stable close causes keep ordinary peer disconnects distinct from malformed
// or failed relay reads. Never place the raw error (which can contain network
// addresses or platform-specific text) in the support-facing cause label.
func relayReadCloseCause(err error) string {
	switch {
	case errors.Is(err, io.EOF):
		return "peer_closed"
	case errors.Is(err, io.ErrUnexpectedEOF):
		return "partial_frame"
	case errors.Is(err, net.ErrClosed):
		return "local_closed"
	case errors.Is(err, syscall.ECONNRESET):
		return "connection_reset"
	default:
		return "read_error"
	}
}

// writeFull is the relay's frame boundary: a successful forwarding decision
// must put the complete encoded frame on the destination connection.  A
// single net.Conn.Write is allowed to report n < len(p), so ignoring n can
// truncate a frame without incrementing forward_errors_total.  The client
// reader then loses stream framing and one encrypted packet silently
// disappears even though the relay counted it as forwarded.
func writeFull(w io.Writer, data []byte) error {
	for len(data) > 0 {
		n, err := w.Write(data)
		if n < 0 || n > len(data) {
			return io.ErrShortWrite
		}
		data = data[n:]
		if err != nil {
			return err
		}
		if n == 0 {
			return io.ErrShortWrite
		}
	}
	return nil
}

func authFailureSource(addr net.Addr) string {
	if addr == nil {
		return "unknown"
	}
	if tcpAddr, ok := addr.(*net.TCPAddr); ok && tcpAddr.IP != nil {
		return tcpAddr.IP.String()
	}
	host, _, err := net.SplitHostPort(addr.String())
	if err != nil {
		host = addr.String()
	}
	host = strings.Trim(strings.TrimSpace(host), "[]")
	if ip := net.ParseIP(host); ip != nil {
		return ip.String()
	}
	host = strings.ToLower(strings.TrimSpace(host))
	if host == "" {
		return "unknown"
	}
	return host
}

func (s *RelayServer) recordAuthFailure(source string) {
	atomic.AddUint64(&s.stats.authFailuresTotal, 1)
	if s.authFailures != nil {
		s.authFailures.recordFailure(source, time.Now())
	}
}

func (s *RelayServer) rejectAuthRateLimited(conn net.Conn, source string) bool {
	if s.authFailures == nil || s.authFailures.allow(source, time.Now()) {
		return false
	}
	atomic.AddUint64(&s.stats.authFailuresTotal, 1)
	atomic.AddUint64(&s.stats.authRateLimitedTotal, 1)
	_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
	_, _ = conn.Write(errorFrame(errAuthRateLimited, "authentication rate limited"))
	return true
}

func (s *RelayServer) handleConn(conn net.Conn) {
	p := &peer{
		conn: conn,
		send: make(chan []byte, s.config.SendQueueCapacity),
		done: make(chan struct{}),
	}
	connStarted := time.Now()
	// First-writer-wins disconnect cause, shared by the read loop, the
	// registration phase, the ticket-expiry timer and the writer goroutine.
	var closeCause atomic.Value
	closeCause.Store("unknown")
	var closeCauseOnce sync.Once

	setCloseCause := func(cause string) {
		closeCauseOnce.Do(func() {
			closeCause.Store(cause)
		})
	}

	var writerWg sync.WaitGroup
	writerWg.Add(1)

	defer func() {
		s.hub.unregister(p)
		close(p.done)
		_ = conn.Close()
		writerWg.Wait()
		atomic.AddInt64(&s.activeConnections, -1)
		if p.writeFailed.Load() {
			setCloseCause("write_failed")
		}
		remote := authFailureSource(conn.RemoteAddr())
		cause, _ := closeCause.Load().(string)
		log.Printf("relay connection closed: node=%q device=%q network=%q remote=%s cause=%s duration=%s",
			p.id, p.deviceID, p.networkID, remote, cause, time.Since(connStarted).Round(time.Millisecond))
	}()

	go func() {
		defer writerWg.Done()
		const maxWriteBatch = 32
		batch := make([][]byte, 0, maxWriteBatch)
		bufs := make(net.Buffers, 0, maxWriteBatch)
		releaseBatch := func(frames [][]byte) {
			for i, frame := range frames {
				p.releaseFrame(frame)
				frames[i] = nil
			}
		}
		for {
			select {
			case frame, ok := <-p.send:
				if !ok || p.revoked.Load() {
					return
				}
				batch = batch[:0]
				batch = append(batch, frame)
			drainLoop:
				for len(batch) < maxWriteBatch {
					select {
					case nextFrame, ok := <-p.send:
						if !ok || p.revoked.Load() {
							break drainLoop
						}
						batch = append(batch, nextFrame)
					default:
						break drainLoop
					}
				}
				bufs = bufs[:0]
				bufs = append(bufs, batch...)
				_ = conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
				var err error
				if len(batch) == 1 {
					err = writeFull(conn, batch[0])
				} else {
					for len(bufs) > 0 {
						var n int64
						n, err = bufs.WriteTo(conn)
						if err != nil {
							break
						}
						if n == 0 && len(bufs) > 0 {
							err = io.ErrShortWrite
							break
						}
					}
				}
				releaseBatch(batch)
				if err != nil {
					p.writeFailed.Store(true)
					setCloseCause("write_failed")
					_ = conn.Close()
					return
				}
			case <-p.done:
				return
			}
		}
	}()

	source := authFailureSource(conn.RemoteAddr())
	if s.rejectAuthRateLimited(conn, source) {
		setCloseCause("auth_rate_limited")
		return
	}

	// Registration timeout
	_ = conn.SetReadDeadline(time.Now().Add(s.config.RegisterTimeout))
	typ, payload, err := readFrame(conn, s.config.MaxFramePayload)
	if err != nil {
		atomic.AddUint64(&s.stats.frameErrorsTotal, 1)
		_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
		if ne, ok := err.(net.Error); ok && ne.Timeout() {
			setCloseCause("register_timeout")
			_, _ = conn.Write(errorFrame(4003, "registration timed out"))
		} else if err == ErrInvalidMagic {
			setCloseCause("register_invalid_magic")
			_, _ = conn.Write(errorFrame(4000, "invalid magic"))
		} else if err == ErrUnsupportedVers {
			setCloseCause("register_unsupported_version")
			_, _ = conn.Write(errorFrame(4001, "unsupported version"))
		} else if err == ErrFrameTooLarge {
			setCloseCause("register_frame_too_large")
			_, _ = conn.Write(errorFrame(4006, "frame too large"))
		} else {
			setCloseCause("register_read_error")
		}
		return
	}

	// ---- Handle legacy MSG_REGISTER (0x01) ----
	if typ == msgRegister {
		if s.config.RequireAuthentication && !s.config.AllowLegacyUnauthenticated {
			s.recordAuthFailure(source)
			setCloseCause("auth_required")
			_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
			_, _ = conn.Write(errorFrame(errAuthRequired, "authentication required"))
			return
		}

		nodeID := string(payload)
		if nodeID == "" || len(nodeID) > 255 || !utf8.Valid(payload) {
			atomic.AddUint64(&s.stats.frameErrorsTotal, 1)
			setCloseCause("register_invalid_node_id")
			_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
			_, _ = conn.Write(errorFrame(4000, "invalid node ID"))
			return
		}

		// Legacy: network_id defaults to "" (empty string)
		s.hub.register(p, "", nodeID)
		atomic.AddUint64(&s.stats.legacyRegistrationsTotal, 1)
		queue(p, makeFrame(msgRegistered, []byte(nodeID)))
		s.handlePostRegister(conn, p, nodeID, "", setCloseCause)
		return
	}

	// ---- Handle MSG_AUTH_REGISTER (0x09) ----
	if typ == msgAuthRegister {
		nodeID, ticket, err := parseAuthRegister(payload)
		if err != nil {
			s.recordAuthFailure(source)
			setCloseCause("auth_invalid_ticket")
			_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
			_, _ = conn.Write(errorFrame(errInvalidTicket, err.Error()))
			return
		}

		// Verify the ticket
		claims, err := s.verifyTicket(ticket)
		if err != nil {
			if errors.Is(err, errRevocationFeedUnavailable) {
				setCloseCause("revocation_feed_unavailable")
				_ = conn.SetWriteDeadline(time.Now().Add(time.Second))
				_ = writeFull(conn, errorFrame(503, "relay authorization temporarily unavailable"))
				return
			}
			s.recordAuthFailure(source)
			setCloseCause("auth_ticket_rejected")
			_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
			code := errInvalidTicket
			msg := err.Error()
			// Map specific error types to proper wire codes
			switch {
			case strings.Contains(msg, "expired"):
				code = errTicketExpired
			case strings.Contains(msg, "not yet valid"):
				code = errTicketNotYetVal
			case strings.Contains(msg, "audience"):
				code = errAudienceMismatch
			case strings.Contains(msg, "unknown kid"):
				code = errUnknownTicketKey
			case strings.Contains(msg, "identity"):
				code = errIdentityMismatch
			case strings.Contains(msg, "network"):
				code = errNetworkMismatch
			}
			_, _ = conn.Write(errorFrame(code, msg))
			return
		}

		// Verify node_id from frame matches ticket
		if nodeID != claims.NodeID {
			s.recordAuthFailure(source)
			setCloseCause("auth_identity_mismatch")
			_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
			_, _ = conn.Write(errorFrame(errIdentityMismatch, "node_id does not match ticket"))
			return
		}

		// Register with network binding
		if !s.registerAuthenticated(p, claims) {
			s.revocationMu.RLock()
			feedReady := s.revocationFeedUsableLocked(time.Now())
			s.revocationMu.RUnlock()
			if !feedReady {
				setCloseCause("revocation_feed_unavailable")
				_ = conn.SetWriteDeadline(time.Now().Add(time.Second))
				_ = writeFull(conn, errorFrame(503, "relay authorization temporarily unavailable"))
				return
			}
			s.recordAuthFailure(source)
			setCloseCause("auth_revoked_at_register")
			return
		}
		queue(p, makeFrame(msgRegistered, []byte(nodeID)))

		// Store ticket expiry for connection lifecycle management
		ticketExpiry := claims.ExpiresAt
		var expiryTimer *time.Timer
		if ticketExpiry != nil && ticketExpiry.Unix() > 0 {
			remaining := time.Until(ticketExpiry.Time)
			if remaining > 0 {
				expiryTimer = time.AfterFunc(remaining, func() {
					// Ticket expiry is a scheduled server-side close: every
					// client whose ticket was issued with the default 5-minute
					// TTL reconnects here.  Logged distinctly so the regular
					// 300-second reconnect cadence is attributable and never
					// confused with idle timeouts or network failures.
					log.Printf("relay ticket expiry: node=%q network=%q remaining=%s closing connection",
						nodeID, claims.NetworkID, remaining.Round(time.Millisecond))
					setCloseCause("ticket_expiry")
					_ = conn.Close()
				})
			} else {
				// Ticket already expired
				s.recordAuthFailure(source)
				setCloseCause("ticket_expired_at_register")
				_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
				_, _ = conn.Write(errorFrame(errTicketExpired, "ticket expired"))
				return
			}
		}

		// If we have a timer, stop it on connection close
		if expiryTimer != nil {
			defer expiryTimer.Stop()
		}

		atomic.AddUint64(&s.stats.authenticatedRegistrationsTotal, 1)
		s.handlePostRegister(conn, p, nodeID, claims.NetworkID, setCloseCause)
		return
	}

	// Unknown first frame type
	_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
	if s.config.RequireAuthentication {
		s.recordAuthFailure(source)
		setCloseCause("auth_required")
		_, _ = conn.Write(errorFrame(errAuthRequired, "authentication required"))
	} else {
		atomic.AddUint64(&s.stats.frameErrorsTotal, 1)
		setCloseCause("register_required")
		_, _ = conn.Write(errorFrame(4002, "registration required"))
	}
}

// handlePostRegister handles the read loop after registration completes.
func (s *RelayServer) handlePostRegister(conn net.Conn, p *peer, nodeID, networkID string, setCloseCause func(string)) {
	for {
		_ = conn.SetReadDeadline(time.Now().Add(s.config.IdleTimeout))
		typ, payload, err := readFrame(conn, s.config.MaxFramePayload)
		if err != nil {
			if !errors.Is(err, io.EOF) && !errors.Is(err, net.ErrClosed) {
				atomic.AddUint64(&s.stats.frameErrorsTotal, 1)
			}
			_ = conn.SetWriteDeadline(time.Now().Add(1 * time.Second))
			if ne, ok := err.(net.Error); ok && ne.Timeout() {
				setCloseCause("idle_timeout")
				_, _ = conn.Write(errorFrame(4009, "idle timeout"))
			} else if err == ErrInvalidMagic {
				setCloseCause("invalid_magic")
				_, _ = conn.Write(errorFrame(4000, "invalid magic"))
			} else if err == ErrUnsupportedVers {
				setCloseCause("unsupported_version")
				_, _ = conn.Write(errorFrame(4001, "unsupported version"))
			} else if err == ErrFrameTooLarge {
				setCloseCause("frame_too_large")
				_, _ = conn.Write(errorFrame(4006, "frame too large"))
			} else {
				setCloseCause(relayReadCloseCause(err))
			}
			return
		}

		if p.revoked.Load() {
			setCloseCause("auth_revoked")
			return
		}
		switch typ {
		case msgRegister:
			newID := string(payload)
			if newID != p.id || !utf8.Valid(payload) {
				atomic.AddUint64(&s.stats.frameErrorsTotal, 1)
				queue(p, errorFrame(4004, "already registered with a different node ID"))
				time.Sleep(50 * time.Millisecond)
				setCloseCause("duplicate_register_conflict")
				return
			}
			queue(p, makeFrame(msgRegistered, []byte(newID)))

		case msgForward:
			dstID, data, ok := parsePeerPayload(payload)
			if !ok {
				atomic.AddUint64(&s.stats.frameErrorsTotal, 1)
				queue(p, errorFrame(4000, "malformed forward payload"))
				continue
			}
			status, message := s.hub.forward(networkID, p.id, dstID, data, s.config.MaxFramePayload)
			if status != 0 {
				atomic.AddUint64(&s.stats.forwardErrorsTotal, 1)
				queue(p, errorFrame(status, message))
			} else {
				atomic.AddUint64(&s.stats.forwardedFramesTotal, 1)
			}

		case msgPing:
			queue(p, makeFrame(msgPong, payload))

		case msgClose:
			setCloseCause("client_close")
			return

		default:
			atomic.AddUint64(&s.stats.frameErrorsTotal, 1)
			queue(p, errorFrame(4000, "unsupported frame type"))
		}
	}
}
