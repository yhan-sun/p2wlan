import { useQuery } from '@tanstack/react-query'
import { useEffect, useRef, useState, type FormEvent } from 'react'
import { api } from '../../api'
import { CopyValue } from '../../CopyValue'
import { Panel, formatDate } from '../../shared/console'
import { getLocale } from '../../i18n'

type Application = { id: string, email: string, expires_at: number }
type ReviewQueue = {
  pending: Application[],
  decisions: { id: string, actor: string, result: 'approved' | 'rejected', decided_at: number }[],
}
const root = '/admin/api/v1/registration-applications'

const cn = {
  title: '注册审批', intro: '请在可信渠道核对申请人、邮箱和审批码。审批前不会创建账号。',
  token: '独立审批令牌', open: '打开待审列表', close: '锁定', refresh: '刷新', empty: '暂无待审申请',
  code: '申请人提供的审批码', approve: '批准', reject: '拒绝', confirm: '确认拒绝这份申请？',
  cancel: '取消', emptyHistory: '暂无审批记录', history: '最近审批操作', approved: '已批准', rejected: '已拒绝',
  expired: '申请已过期、已处理，或账号已存在。请刷新列表。', wrongCode: '审批码不匹配。请向申请人核对。',
  denied: '审批令牌无效。', unavailable: '未能确认结果。请先刷新，再决定是否重试。', done: '审批结果已保存。',
  expires: '到期时间', loading: '读取中…',
}
const en: typeof cn = {
  title: 'Registration review', intro: 'Verify the applicant, email and approval code through a trusted channel. No account exists before approval.',
  token: 'Separate reviewer token', open: 'Open queue', close: 'Lock', refresh: 'Refresh', empty: 'No pending applications',
  code: 'Approval code from applicant', approve: 'Approve', reject: 'Reject', confirm: 'Reject this application?',
  cancel: 'Cancel', emptyHistory: 'No review activity yet', history: 'Recent decisions', approved: 'Approved', rejected: 'Rejected',
  expired: 'Application expired, was already reviewed, or the account exists. Refresh the queue.', wrongCode: 'The code does not match. Check with the applicant.',
  denied: 'Invalid reviewer token.', unavailable: 'Could not confirm the result. Refresh before retrying.', done: 'Decision saved.',
  expires: 'Expires', loading: 'Loading…',
}

export function RegistrationReview() {
  const options = useQuery({
    queryKey: ['registration-review-options'],
    queryFn: ({ signal }) => api<{ review_enabled: boolean }>('/registration-options', signal),
    retry: false,
  })
  return options.data?.review_enabled ? <ReviewPanel /> : null
}

function ReviewPanel() {
  const words = getLocale() === 'en-US' ? en : cn
  const [draft, setDraft] = useState('')
  const [queue, setQueue] = useState<ReviewQueue | null>(null)
  const [confirm, setConfirm] = useState('')
  const [busy, setBusy] = useState(false)
  const [feedback, setFeedback] = useState<{ text: string, failed: boolean }>()
  const token = useRef('')
  const request = useRef<AbortController | null>(null)
  useEffect(() => () => { request.current?.abort(); token.current = '' }, [])

  function lock() {
    request.current?.abort()
    request.current = null
    token.current = ''
    setDraft('')
    setQueue(null)
    setConfirm('')
    setBusy(false)
    setFeedback(undefined)
  }

  async function run(bearer: string, decision?: { id: string, choice: 'approve' | 'reject', code?: string }) {
    if (!bearer || request.current) return
    const current = new AbortController()
    request.current = current
    setBusy(true)
    setFeedback(undefined)
    const headers = { Authorization: 'Bearer ' + bearer, Accept: 'application/json' }
    try {
      if (decision) {
        const result = await fetch(root + '/' + encodeURIComponent(decision.id), {
          method: 'POST', headers: { ...headers, 'Content-Type': 'application/json' },
          body: JSON.stringify({ decision: decision.choice, code: decision.code }),
          cache: 'no-store', credentials: 'omit', redirect: 'error', signal: current.signal,
        })
        if (result.status === 409) {
          const payload = await result.json() as { code?: string }
          if (request.current === current) setFeedback({ text: payload.code === 'approval_code_mismatch' ? words.wrongCode : words.expired, failed: true })
          return
        }
        if (result.status === 401) {
          lock()
          setFeedback({ text: words.denied, failed: true })
          return
        }
        if (!result.ok) throw new Error('review failed')
        if (request.current !== current) return
        setConfirm('')
        setQueue(null)
      }
      const response = await fetch(root, { headers, cache: 'no-store', credentials: 'omit', redirect: 'error', signal: current.signal })
      if (request.current !== current) return
      if (response.status === 401) {
        lock()
        setFeedback({ text: words.denied, failed: true })
        return
      }
      const data = response.ok ? await response.json() as ReviewQueue : null
      if (request.current !== current) return
      if (!data) throw new Error('queue unavailable')
      setQueue(data)
      token.current = bearer
      setDraft('')
      if (decision) setFeedback({ text: words.done, failed: false })
    } catch {
      if (request.current === current) setFeedback({ text: words.unavailable, failed: true })
    } finally {
      if (request.current === current) {
        request.current = null
        setBusy(false)
      }
    }
  }

  function approve(event: FormEvent<HTMLFormElement>, id: string) {
    event.preventDefault()
    const form = event.currentTarget
    const code = String(new FormData(form).get('code') || '').trim()
    if (!code || !token.current || request.current) return
    form.reset()
    void run(token.current, { id, choice: 'approve', code })
  }

  return <Panel title={words.title} subtitle={words.intro} className="registration-review">
    {token.current
      ? <div className="registration-actions">
          <button type="button" className="button secondary" onClick={() => void run(token.current)} disabled={busy}>{words.refresh}</button>
          <button type="button" className="button secondary" onClick={lock}>{words.close}</button>
        </div>
      : <form className="registration-actions" onSubmit={(event) => { event.preventDefault(); void run(draft.trim()) }}>
          <input type="password" aria-label={words.token} placeholder={words.token} autoComplete="off" maxLength={256} value={draft} onChange={(event) => setDraft(event.target.value)} required />
          <button type="submit" className="button primary" disabled={busy}>{words.open}</button>
        </form>}
    {busy && <p role="status">{words.loading}</p>}
    {feedback && <p role={feedback.failed ? 'alert' : 'status'}>{feedback.text}</p>}
    {queue && <>
      {queue.pending.length === 0 && <p>{words.empty}</p>}
      <ul className="registration-list">{queue.pending.map((item) =>
        <li key={item.id}>
          <strong>{item.email}</strong>
          <div className="registration-id"><code>{item.id}</code><CopyValue value={item.id} compact /></div>
          <small>{words.expires}: {formatDate(item.expires_at)}</small>
          <form className="registration-actions" onSubmit={(event) => approve(event, item.id)}>
            <input type="text" name="code" aria-label={words.code} placeholder={words.code} autoComplete="off" maxLength={64} required />
            <button type="submit" className="button primary" disabled={busy || confirm === item.id}>{words.approve}</button>
            <button type="button" className="button secondary" disabled={busy} onClick={() => setConfirm(item.id)}>{words.reject}</button>
          </form>
          {confirm === item.id && <div className="registration-actions">
            <span role="status">{words.confirm}</span>
            <button type="button" className="button secondary" disabled={busy} onClick={() => void run(token.current, { id: item.id, choice: 'reject' })}>{words.reject}</button>
            <button type="button" className="button secondary" onClick={() => setConfirm('')}>{words.cancel}</button>
          </div>}
        </li>
      )}</ul>
      <details>
        <summary>{words.history}</summary>
        {queue.decisions.length === 0 && <p>{words.emptyHistory}</p>}
        <ul className="registration-list">{queue.decisions.map((item) => <li key={item.id}>
          <strong>{item.result === 'approved' ? words.approved : words.rejected}</strong>
          <small>{formatDate(item.decided_at)} · {item.actor}</small>
          <div className="registration-id"><code>{item.id}</code><CopyValue value={item.id} compact /></div>
        </li>)}</ul>
      </details>
    </>}
  </Panel>
}
