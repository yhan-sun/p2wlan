import { useQuery, useQueryClient } from '@tanstack/react-query'
import { useEffect, useRef, useState } from 'react'
import { ApiError, api, setAccountStatus, type AccountAction } from '../../api'
import { Panel } from '../../components/ui/console'
import { tr } from '../../i18n'
import type { AdminAccount, RegistrationOptions } from '../../types'
import { accountStatusLabel } from './accountStatus'

type Feedback = { kind: 'denied' | 'conflict' | 'failed' | 'done' | 'savedRefreshFailed'; failed: boolean }

const actionText: Record<AccountAction, { button: string; confirm: string }> = {
  disable: { button: '禁用账号', confirm: '确认禁用该账号？禁用会撤销全部设备凭据、已签发 Relay Ticket 与控制会话。' },
  restore: { button: '恢复账号', confirm: '确认恢复该账号？旧 JWT、设备凭据与 Relay Ticket 不会复活，用户需要重新登录并登记新凭据。' },
  ban: { button: '封禁账号', confirm: '确认封禁该账号？封禁会撤销全部设备凭据、已签发 Relay Ticket 与控制会话。' },
}

export function AccountStatusControls({ account }: { account: AdminAccount }) {
  const queryClient = useQueryClient()
  const options = useQuery({
    queryKey: ['registration-review-options'],
    queryFn: ({ signal }) => api<RegistrationOptions>('/registration-options', signal),
    retry: false,
  })
  const [token, setToken] = useState('')
  const [draft, setDraft] = useState('')
  const [confirm, setConfirm] = useState<AccountAction | ''>('')
  const [busy, setBusy] = useState(false)
  const [feedback, setFeedback] = useState<Feedback>()
  const request = useRef<AbortController | null>(null)
  const status = account.status || 'unknown'
  const choices: AccountAction[] = status === 'active' ? ['disable', 'ban'] : status === 'disabled' ? ['restore', 'ban'] : status === 'banned' ? ['restore'] : []

  useEffect(() => () => {
    request.current?.abort()
    setToken('')
  }, [])

  if (options.data?.account_write_enabled !== true) return null

  async function run(bearer: string, action: AccountAction) {
    if (!bearer || request.current) return
    const current = new AbortController()
    request.current = current
    setBusy(true)
    setFeedback(undefined)
    try {
      await setAccountStatus(account.id, action, bearer, current.signal)
      if (request.current !== current) return
      setConfirm('')
      setFeedback({ kind: 'done', failed: false })
      try {
        await Promise.all([
          queryClient.invalidateQueries({ queryKey: ['account-summary', account.id] }),
          queryClient.invalidateQueries({ queryKey: ['accounts', 'cursor'] }),
        ])
      } catch {
        if (request.current === current) setFeedback({ kind: 'savedRefreshFailed', failed: true })
      }
    } catch (error) {
      if (request.current !== current) return
      if (error instanceof ApiError && error.status === 401) {
        setToken('')
        setConfirm('')
        setFeedback({ kind: 'denied', failed: true })
        return
      }
      if (error instanceof ApiError && error.status === 409) {
        setConfirm('')
        setFeedback({ kind: 'conflict', failed: true })
        return
      }
      setFeedback({ kind: 'failed', failed: true })
    } finally {
      if (request.current === current) {
        request.current = null
        setBusy(false)
      }
    }
  }

  return <Panel title={tr('账号访问控制')} subtitle={tr('禁用或封禁会立即撤销该账号的 JWT、设备凭据、Relay Ticket 和控制 WebSocket；恢复不会复活旧凭据。')} className="registration-review account-status-controls">
    <p className="account-status-summary">{tr('当前状态')}: <span className={`account-status-badge ${status === 'active' ? 'status-active' : status === 'disabled' ? 'status-disabled' : status === 'banned' ? 'status-banned' : 'status-unknown'}`}>{accountStatusLabel(account.status)}</span></p>
    {!token
      ? <form className="registration-actions" onSubmit={(event) => {
          event.preventDefault()
          const value = draft.trim()
          if (value) {
            setToken(value)
            setDraft('')
          }
        }}>
          <input type="password" aria-label={tr('独立管理员写令牌')} placeholder={tr('独立管理员写令牌')} autoComplete="off" maxLength={256} value={draft} onChange={(event) => setDraft(event.target.value)} required />
          <button type="submit" className="button primary" disabled={busy}>{tr('解锁')}</button>
        </form>
      : <div className="registration-actions">
          {choices.map((action) => <button key={action} type="button" className={action === 'restore' ? 'button primary' : 'button secondary'} disabled={busy || Boolean(confirm)} onClick={() => { setConfirm(action); setFeedback(undefined) }}>{tr(actionText[action].button)}</button>)}
          <button type="button" className="button secondary" onClick={() => { request.current?.abort(); request.current = null; setToken(''); setConfirm(''); setBusy(false); setFeedback(undefined) }}>{tr('锁定')}</button>
        </div>}
    {confirm && <div className="registration-actions" role="group" aria-label={tr(actionText[confirm].button)}>
      <span role="status">{tr(actionText[confirm].confirm)}</span>
      <button type="button" className="button secondary" disabled={busy} onClick={() => void run(token, confirm)}>{tr(actionText[confirm].button)}</button>
      <button type="button" className="button secondary" disabled={busy} onClick={() => setConfirm('')}>{tr('取消')}</button>
    </div>}
    {busy && <p role="status">{tr('正在提交…')}</p>}
    {feedback && <p role={feedback.failed ? 'alert' : 'status'}>{tr(feedback.kind === 'denied' ? '写令牌无效。' : feedback.kind === 'conflict' ? '账号状态已变化，请刷新后确认。' : feedback.kind === 'done' ? '账号状态已更新。' : feedback.kind === 'savedRefreshFailed' ? '状态已更新，但刷新账号详情失败，请刷新页面确认。' : '账号状态更新失败，未改变任何访问权限。')}</p>}
  </Panel>
}
