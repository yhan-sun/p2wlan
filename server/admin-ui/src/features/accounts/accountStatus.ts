import { tr } from '../../i18n'

export function accountStatusLabel(status?: string): string {
  switch (status) {
    case 'active': return tr('正常')
    case 'disabled': return tr('已禁用')
    case 'banned': return tr('已封禁')
    default: return tr('未知')
  }
}

export function accountStatusClass(status?: string): string {
  switch (status) {
    case 'active': return 'status-active'
    case 'disabled': return 'status-disabled'
    case 'banned': return 'status-banned'
    default: return 'status-unknown'
  }
}
