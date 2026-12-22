import { StatusIcon } from '../../shared/StatusIcon'
import { useQuery } from '@tanstack/react-query'
import { Activity, CircleAlert } from 'lucide-react'
import { useEffect, useId, useRef, useState, type ReactNode, type MouseEvent } from 'react'
import { getLocale, tr } from '../../i18n'
import { QueryStatus, useAutoRefresh } from '../../refresh'
import { TREND_WINDOWS, bucketP95, connectionTrends, isMissingTrendNetwork, lineSegments, readHealthSearch, summarizeTrends, trendAxisMax, trendPlotBucket, type TrendBucket } from './trends'
import { useConnectionSearchParams } from './useConnectionSearch'

const PLOT_TOP = 10
const PLOT_LEFT = 42
const PLOT_RIGHT = 12
const DEFAULT_CHART_WIDTH = 708

function count(value: number) {
  return new Intl.NumberFormat(getLocale()).format(value)
}

function hourLabel(unix: number, full = false) {
  return new Intl.DateTimeFormat(getLocale(), {
    month: '2-digit', day: '2-digit', hour: '2-digit',
    ...(full ? { minute: '2-digit' as const, timeZoneName: 'short' as const } : {}),
  }).format(unix * 1000)
}

function ChartFrame({ title, legend, max, buckets, selectedIndex, onSelect, width, height, children, readout, markerSeries = [] }: {
  title: string
  legend: ReactNode
  max: number
  buckets: TrendBucket[]
  selectedIndex: number
  onSelect: (index: number) => void
  width: number
  height: number
  children: ReactNode
  readout: (bucket: TrendBucket) => Array<{ kind: string; label: string; value: string }>
  markerSeries?: Array<{ kind: string; values: Array<number | null> }>
}) {
  const titleId = useId()
  const canvasWidth = width + PLOT_LEFT + PLOT_RIGHT
  const canvasHeight = height + 36
  const [hoveredHour, setHoveredHour] = useState<number | null>(null)
  const hoveredIndex = hoveredHour === null ? -1 : buckets.findIndex((bucket) => bucket.bucket_start === hoveredHour)
  const activeIndex = hoveredIndex < 0 ? selectedIndex : hoveredIndex
  const hovered = hoveredIndex >= 0 ? buckets[hoveredIndex] : null
  const indexAt = (event: MouseEvent<SVGSVGElement>) => {
    const bounds = event.currentTarget.getBoundingClientRect()
    if (bounds.width <= 0 || bounds.height <= 0) return null
    const y = (event.clientY - bounds.top) / bounds.height * canvasHeight - PLOT_TOP
    const x = (event.clientX - bounds.left) / bounds.width * canvasWidth - PLOT_LEFT
    return trendPlotBucket(x, y, width, height, buckets.length)
  }
  return <div className="trend-chart">
    <div className="trend-chart-heading"><h3 id={titleId}>{title}</h3><div className="trend-legend">{legend}</div></div>
    <div className="trend-plot" onPointerLeave={() => setHoveredHour(null)}>
    <svg viewBox={`0 0 ${canvasWidth} ${canvasHeight}`} role="img" aria-labelledby={titleId} onPointerMove={(event) => {
      if (event.pointerType !== 'mouse' && event.pointerType !== 'pen') return
      const index = indexAt(event)
      setHoveredHour(index === null ? null : buckets[index].bucket_start)
    }} onClick={(event) => {
      const index = indexAt(event)
      if (index !== null) onSelect(index)
    }}>
      <g transform={`translate(${PLOT_LEFT},${PLOT_TOP})`}>
        {[0, 0.5, 1].map((part) => <g key={part}>
          <line x1="0" x2={width} y1={height * part} y2={height * part} className="trend-grid" />
          <text x="-8" y={height * part + 4} textAnchor="end" className="trend-axis">{new Intl.NumberFormat(getLocale(), { notation: 'compact', maximumFractionDigits: 1 }).format(max * (1 - part))}</text>
        </g>)}
        <rect x={activeIndex * width / buckets.length} y="0" width={width / buckets.length} height={height} className="trend-highlight" />
        {children}
        <line x1={(activeIndex + 0.5) * width / buckets.length} x2={(activeIndex + 0.5) * width / buckets.length} y1="0" y2={height} className="trend-cursor" />
        {markerSeries.map(({kind, values}) => {
          const value = values[activeIndex]
          return value === null || value === undefined || !Number.isFinite(value) ? null
            : <circle key={kind} className={`trend-marker trend-${kind}`} cx={(activeIndex + 0.5) * width / buckets.length} cy={height - value / max * height} r="3.5" />
        })}
      </g>
      <text x={PLOT_LEFT} y={height + 29} className="trend-axis">{hourLabel(buckets[0].bucket_start)}</text>
      {buckets.length > 1 && <text x={PLOT_LEFT + width} y={height + 29} textAnchor="end" className="trend-axis">{hourLabel(buckets[buckets.length - 1].bucket_start)}</text>}
    </svg>
    {hovered && <div aria-hidden="true" className={`trend-tooltip ${hoveredIndex < buckets.length / 2 ? 'at-end' : 'at-start'}`}>
      <strong>{hourLabel(hovered.bucket_start, true)}</strong>
      {readout(hovered).map(({kind, label, value}) => <div key={kind}><span><i className={`trend-key trend-${kind}`} />{label}</span><b>{value}</b></div>)}
    </div>}
    </div>
  </div>
}

function Legend({ kind, children }: { kind: string; children: ReactNode }) {
  return <span><i className={`trend-key trend-${kind}`} />{children}</span>
}

function Lines({ values, max, kind, width, height }: { values: Array<number | null>; max: number; kind: string; width: number; height: number }) {
  return <g className={`trend-line trend-${kind}`}>{lineSegments(values, max, width, height).map((points, index) => points.length === 1
    ? <circle key={index} cx={points[0][0]} cy={points[0][1]} r="2.5" />
    : <polyline key={index} points={points.map(([x, y]) => `${x},${y}`).join(' ')} />)}</g>
}

function TrendCharts({ buckets, selectedHour, onHourChange }: { buckets: TrendBucket[]; selectedHour: number | null; onHourChange: (hour: number) => void }) {
  const sliderId = useId()
  const chartGrid = useRef<HTMLDivElement>(null)
  const [chartWidth, setChartWidth] = useState(DEFAULT_CHART_WIDTH)
  useEffect(() => {
    const grid = chartGrid.current
    if (!grid) return
    const measure = () => {
      const width = grid.clientWidth
      if (width > 0) setChartWidth(width)
    }
    measure()
    const observer = new ResizeObserver(measure)
    observer.observe(grid)
    return () => observer.disconnect()
  }, [])
  const width = Math.max(1, chartWidth - PLOT_LEFT - PLOT_RIGHT)
  const height = chartWidth < 430 ? 112 : 150
  const matchedIndex = buckets.findIndex((bucket) => bucket.bucket_start === selectedHour)
  const selectedIndex = matchedIndex < 0 ? buckets.length - 1 : matchedIndex
  const selected = buckets[selectedIndex]
  const onSelect = (index: number) => onHourChange(buckets[index].bucket_start)
  const maxSamples = trendAxisMax(Math.max(0, ...buckets.map((bucket) => bucket.accepted_observation_samples)))
  const events = [
    {kind: 'switch', values: buckets.map((bucket) => bucket.path_switches)},
    {kind: 'direct-failure', values: buckets.map((bucket) => bucket.direct_failures)},
    {kind: 'relay-failure', values: buckets.map((bucket) => bucket.relay_failures)},
  ]
  const maxEvents = trendAxisMax(Math.max(0, ...events.flatMap((series) => series.values)))
  const average = buckets.map((bucket) => bucket.validation_rtt_samples > 0 ? bucket.average_validation_rtt_ms ?? null : null)
  const p95 = buckets.map((bucket) => { const value = bucketP95(bucket); return value.kind === 'bound' ? value.value : null })
  const maxRTT = trendAxisMax(Math.max(0, ...average.map((value) => value ?? 0), ...p95.map((value) => value ?? 0)))
  const p95Value = bucketP95(selected)
  const chartProps = { buckets, selectedIndex, onSelect, width, height }
  const plotSize = { width, height }
  return <>
    {selectedHour !== null && matchedIndex < 0 && <p className="connection-context-note" role="status">{tr('所选小时不在当前窗口内，下面显示最近一小时；可调整趋势窗口。')}</p>}
    <div className="trend-hour-detail">
      <label htmlFor={sliderId}>{tr('查看小时明细')}<strong>{hourLabel(selected.bucket_start, true)}</strong></label>
      <input id={sliderId} type="range" min="0" max={buckets.length - 1} value={selectedIndex} onChange={(event) => onSelect(Number(event.target.value))} aria-valuetext={hourLabel(selected.bucket_start, true)} />
      <dl>
        <div><dt>{tr('观测样本')}</dt><dd>{count(selected.accepted_observation_samples)}</dd></div>
        <div><dt>{tr('Direct 样本占比')}</dt><dd>{selected.accepted_observation_samples > 0 ? `${(selected.direct_observation_samples / selected.accepted_observation_samples * 100).toFixed(1)}%` : '—'}</dd></div>
        <div><dt>{tr('切换')}</dt><dd>{count(selected.path_switches)}</dd></div>
        <div><dt>{tr('Direct / Relay 失败')}</dt><dd>{count(selected.direct_failures)} / {count(selected.relay_failures)}</dd></div>
        <div><dt>{tr('平均 RTT')}</dt><dd>{selected.validation_rtt_samples > 0 && selected.average_validation_rtt_ms !== undefined ? `${count(selected.average_validation_rtt_ms)} ms` : '—'}</dd></div>
        <div><dt>{tr('P95 分桶上界')}</dt><dd>{p95Value.kind === 'empty' ? '—' : p95Value.kind === 'overflow' ? '> 10,000 ms' : `≤ ${count(p95Value.value)} ms`}</dd></div>
      </dl>
      <span className="trend-detail-note">{tr('RTT 样本数')}：{count(selected.validation_rtt_samples)} · {tr('Direct / Relay / 无路径样本')}：{count(selected.direct_observation_samples)} / {count(selected.relay_observation_samples)} / {count(selected.no_path_observation_samples)}</span>
    </div>
    <div className="trend-charts" ref={chartGrid}>
      <ChartFrame {...chartProps} title={tr('每小时路径观测样本')} max={maxSamples} readout={(bucket) => [
        {kind: 'direct', label: 'Direct', value: count(bucket.direct_observation_samples)},
        {kind: 'relay', label: 'Relay', value: count(bucket.relay_observation_samples)},
        {kind: 'none', label: tr('无路径'), value: count(bucket.no_path_observation_samples)},
      ]} legend={<><Legend kind="direct">Direct</Legend><Legend kind="relay">Relay</Legend><Legend kind="none">{tr('无路径')}</Legend></>}>
        {buckets.map((bucket, index) => {
          let below = 0
          return <g key={bucket.bucket_start}>{[
            ['direct', bucket.direct_observation_samples], ['relay', bucket.relay_observation_samples], ['none', bucket.no_path_observation_samples],
          ].map(([kind, value]) => {
            const barHeight = Number(value) / maxSamples * height
            below += barHeight
            return <rect key={kind} className={`trend-bar trend-${kind}`} x={(index + 0.09) * width / buckets.length} y={height - below} width={width / buckets.length * 0.82} height={barHeight} />
          })}</g>
        })}
      </ChartFrame>
      <ChartFrame {...chartProps} title={tr('每小时切换与失败')} max={maxEvents} markerSeries={events} readout={(bucket) => [
        {kind: 'switch', label: tr('切换'), value: count(bucket.path_switches)},
        {kind: 'direct-failure', label: tr('Direct 失败'), value: count(bucket.direct_failures)},
        {kind: 'relay-failure', label: tr('Relay 失败'), value: count(bucket.relay_failures)},
      ]} legend={<><Legend kind="switch">{tr('切换')}</Legend><Legend kind="direct-failure">{tr('Direct 失败')}</Legend><Legend kind="relay-failure">{tr('Relay 失败')}</Legend></>}>
        {events.map(({kind, values}) => <Lines key={kind} {...plotSize} values={values} max={maxEvents} kind={kind} />)}
      </ChartFrame>
      <ChartFrame {...chartProps} title={tr('每小时验证 RTT（ms）')} max={maxRTT} markerSeries={[{kind: 'average', values: average}, {kind: 'p95', values: p95}]} readout={(bucket) => {
        const p95 = bucketP95(bucket)
        return [
          {kind: 'average', label: tr('平均 RTT'), value: bucket.validation_rtt_samples > 0 && bucket.average_validation_rtt_ms !== undefined ? `${count(bucket.average_validation_rtt_ms)} ms` : '—'},
          {kind: 'p95', label: tr('P95 分桶上界'), value: p95.kind === 'empty' ? '—' : p95.kind === 'overflow' ? '> 10,000 ms' : `≤ ${count(p95.value)} ms`},
        ]
      }} legend={<><Legend kind="average">{tr('平均 RTT')}</Legend><Legend kind="p95">{tr('P95 分桶上界')}</Legend></>}>
        <Lines {...plotSize} values={average} max={maxRTT} kind="average" />
        <Lines {...plotSize} values={p95} max={maxRTT} kind="p95" />
        {buckets.map((bucket, index) => bucketP95(bucket).kind === 'overflow' && <g key={bucket.bucket_start} className="trend-overflow"><title>{tr('P95 超出 10000 ms 分桶上界')}</title><StatusIcon name="attention" size={12} x={(index + 0.5) * width / buckets.length - 6} y={0} /></g>)}
      </ChartFrame>
    </div>
  </>
}

export function ConnectionTrends({ networkId, windowHours, onWindowChange, onClearNetwork }: {
  networkId: string
  windowHours: number
  onWindowChange: (hours: number) => void
  onClearNetwork: () => void
}) {
  const [searchParams, setSearchParams] = useConnectionSearchParams()
  const { selectedHour } = readHealthSearch(searchParams)
  const selectHour = (hour: number) => setSearchParams((current) => {
    const next = new URLSearchParams(current)
    next.set('trend_hour', String(hour))
    return next
  }, { replace: true })
  const interval = useAutoRefresh(60_000)
  const result = useQuery({
    queryKey: ['connection-trends', networkId, windowHours],
    queryFn: ({ signal }) => connectionTrends(networkId, windowHours, signal),
    retry: (failures, error) => failures < 1 && !isMissingTrendNetwork(networkId, error),
    refetchInterval: ({ state }) => isMissingTrendNetwork(networkId, state.error) ? false : interval,
  })
  const missingNetwork = isMissingTrendNetwork(networkId, result.error)
  const data = result.data
  const totals = data ? summarizeTrends(data.buckets) : null
  return <section className="panel-v2 connection-trends">
    <header className="panel-v2-header">
      <div><h2>{tr('连接历史趋势')}</h2><p>{tr('按小时汇总，当前小时尚未结束。时间按浏览器所在时区显示。')}</p></div>
      <div className="health-window-switch" role="group" aria-label={tr('趋势窗口')}>
        {TREND_WINDOWS.map((hours) => <button type="button" key={hours} className={windowHours === hours ? 'active' : ''} aria-pressed={windowHours === hours} onClick={() => onWindowChange(hours)}>{hours === 24 ? '24h' : hours === 168 ? '7d' : '30d'}</button>)}
      </div>
    </header>
    <div className="trend-body">
      {!missingNetwork && <QueryStatus queries={[result]} />}
      {missingNetwork ? <div className="error-block" role="alert">
        <CircleAlert size={18} />
        <div><strong>{tr('所选网络已不存在')}</strong><span>{tr('可能已被删除。切回全部网络可继续查看趋势。')}</span><button type="button" className="button secondary compact" onClick={onClearNetwork}>{tr('查看全部网络趋势')}</button></div>
      </div> : !data ? result.fetchStatus === 'paused'
        ? <div className="trend-empty" role="status"><CircleAlert size={20} />{tr('浏览器当前离线，无法访问控制面。网络恢复后会自动重新请求。')}</div>
        : result.isPending
          ? <div className="loading-block" role="status"><div className="spinner" />{tr('正在读取历史趋势…')}</div>
          : <div className="error-block" role="alert"><CircleAlert size={18} /><div><strong>{tr('无法加载趋势')}</strong><span>{result.error instanceof Error ? tr(result.error.message) : tr('无法加载数据')}</span></div></div>
        : <>
          <div className="trend-totals">
            <div><span>{tr('观测样本')}</span><strong>{count(totals!.samples)}</strong></div>
            <div><span>{tr('Direct 样本占比')}</span><strong>{totals!.directShare === null ? '—' : `${(totals!.directShare * 100).toFixed(1)}%`}</strong></div>
            <div><span>{tr('切换')}</span><strong>{count(totals!.switches)}</strong></div>
            <div><span>{tr('显式路径失败')}</span><strong>{count(totals!.failures)}</strong></div>
          </div>
          {totals!.samples === 0 && <div className="trend-empty" role="status"><Activity size={19} /><span>{tr('此窗口没有已提交的观测样本；不代表路径在线或业务可达。')}</span></div>}
          {data.buckets.length > 0 && <TrendCharts key={JSON.stringify([networkId, windowHours])} buckets={data.buckets} selectedHour={selectedHour} onHourChange={selectHour} />}
          {totals!.rttSamples === 0 && <p className="trend-detail-note">{tr('此窗口没有 RTT 验证样本，图中保留空缺。')}</p>}
        </>}
      <p className="trend-semantics">{tr('样本占比不是在线时长、流量占比或 SLA。P95 是固定直方图的分桶上界，三角标记表示超过 10000 ms；没有样本的小时不会补成 0 ms。')}</p>
    </div>
  </section>
}
