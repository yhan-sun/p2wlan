import { createRoot } from 'react-dom/client'
import { MemoryRouter } from 'react-router-dom'
import '../../src/styles/app.css'
import { DataTable } from '../../src/shared/console'
import { TopologyCanvas } from '../../src/features/relationships/TopologyCanvas'
import type { AdminTopology } from '../../src/types'

declare global {
  interface Window {
    __fixture: { rowClicks: number; cellClicks: number }
  }
}

window.__fixture = { rowClicks: 0, cellClicks: 0 }

const topology: AdminTopology = {
  generated_at: 1_700_000_000,
  graph_kind: 'control_relationships',
  scope: 'global',
  path_observation_available: true,
  path_observation_note: '',
  nodes: [
    { id: 'account:a', kind: 'account', label: 'Alice Academy', account_id: 'a', username: 'Alice', has_personal_devices: true },
    { id: 'network:n', kind: 'network', label: 'Office', network_id: 'n', cidr: '10.20.0.0/16', owner_id: 'a' },
    { id: 'device:online', kind: 'device', label: 'Office laptop', account_id: 'a', username: 'Alice', network_id: 'n', virtual_ip: '10.20.0.2', online: true, platform: 'macOS' },
    { id: 'device:offline', kind: 'device', label: 'Backup NAS', account_id: 'a', username: 'Alice', network_id: 'n', virtual_ip: '10.20.0.3', online: false, platform: 'linux' },
  ],
  edges: [
    { id: 'membership:a:n', kind: 'membership', source: 'account:a', target: 'network:n', role: 'owner' },
    { id: 'attachment:n:online', kind: 'attachment', source: 'network:n', target: 'device:online' },
    { id: 'attachment:n:offline', kind: 'attachment', source: 'network:n', target: 'device:offline' },
  ],
}

const rows = [
  { id: 'row-1', name: 'Row one', detail: '10.20.0.1' },
  { id: 'row-2', name: 'Row two', detail: '10.20.0.2' },
]

const columns = [
  { accessorKey: 'name', header: 'Name' },
  { accessorKey: 'detail', header: 'Detail' },
  {
    id: 'action',
    header: 'Action',
    cell: ({ row }: { row: { original: { id: string } } }) => (
      <button
        type="button"
        className="button secondary compact"
        data-cell-action={row.original.id}
        onClick={() => { window.__fixture.cellClicks += 1 }}
      >
        Inspect
      </button>
    ),
  },
]

function Fixture() {
  return (
    <MemoryRouter initialEntries={['/relationships']}>
      <div id="page-bg"><button type="button" id="bg-button">Background action</button></div>
      <main id="fixture-main" style={{ display: 'grid', gap: 20, padding: 20 }}>
        <section data-testid="topology-host" style={{ minWidth: 0 }}>
          <TopologyCanvas data={topology} networkId="n" accountId="a" />
        </section>
        <section data-testid="table-host" className="data-table-container">
          <DataTable data={rows} columns={columns as never} onRowClick={() => { window.__fixture.rowClicks += 1 }} />
        </section>
      </main>
    </MemoryRouter>
  )
}

createRoot(document.getElementById('root')!).render(<Fixture />)
