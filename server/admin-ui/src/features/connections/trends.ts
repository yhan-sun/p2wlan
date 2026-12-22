import { ApiError, api } from '../../api'
import { readConnectionSearch, selectConnectionSearch } from './connectionNavigation'

export interface TrendBucket {
  bucket_start: number
  accepted_observation_samples: number
  direct_observation_samples: number
  relay_observation_samples: number
  no_path_observation_samples: number
  path_switches: number
  direct_failures: number
  relay_failures: number
  validation_rtt_samples: number
  average_validation_rtt_ms?: number
  max_validation_rtt_ms?: number
  validation_rtt_p50_upper_bound_ms?: number
  validation_rtt_p95_upper_bound_ms?: number
  validation_rtt_histogram: {
    le_50_ms: number
    le_100_ms: number
    le_250_ms: number
    le_500_ms: number
    le_1000_ms: number
    le_3000_ms: number
    le_10000_ms: number
    gt_10000_ms: number
  }
}

export interface ConnectionTrendData {
  schema_version: number
  generated_at: number
  bucket_seconds: number
  window_hours: number
  retention_hours: number
  network_id?: string
  network_name?: string
  sample_semantics: string
  percentile_semantics: string
  rtt_bucket_bounds_ms: number[]
  buckets: TrendBucket[]
}

export const TREND_WINDOWS = [24, 168, 720] as const
export const HEALTH_SIGNALS = ['reporter_offline', 'stale_observation', 'no_active_path', 'frequent_path_switching', 'repeated_path_failures'] as const
export const HEALTH_PAGE_SIZE = 25

/** Trend windows contain the current UTC hour plus the preceding N - 1 buckets. */
export function trendWindowForTimestamp(createdAt: number, now = Date.now() / 1000): number {
  const requiredBuckets = Math.max(1, Math.floor(now / 3600) - Math.floor(createdAt / 3600) + 1)
  return TREND_WINDOWS.find((hours) => hours >= requiredBuckets) ?? TREND_WINDOWS[TREND_WINDOWS.length - 1]
}

export function connectionTrends(networkId: string, windowHours: number, signal?: AbortSignal) {
  const params = new URLSearchParams({ window_hours: String(windowHours) })
  if (networkId) params.set('network_id', networkId)
  return api<ConnectionTrendData>(`/connection-trends?${params}`, signal)
}

export function isMissingTrendNetwork(networkId: string, error: unknown): boolean {
  return Boolean(networkId) && error instanceof ApiError && error.status === 404 && error.message === 'network not found'
}

export interface HealthDirection {
  network_id: string
  reporting_device_id: string
  remote_device_id: string
}

export function readHealthSearch(params: URLSearchParams) {
  const windowSeconds = Number(params.get('window_seconds'))
  const trendHours = Number(params.get('window_hours'))
  const alertSignal = params.get('signal') ?? ''
  const rawPage = Number(params.get('alert_page') ?? 1)
  const alertPage = Number.isSafeInteger(rawPage) && rawPage > 0 && Number.isSafeInteger((rawPage - 1) * HEALTH_PAGE_SIZE) ? rawPage : 1
  const hour = Number(params.get('trend_hour'))
  const direction = readConnectionSearch(params).selected
  return {
    networkId: params.get('network_id') ?? '',
    accountId: params.get('account_id') || params.get('user_id') || '',
    deviceId: params.get('device_id') ?? '',
    windowSeconds: [3600, 21600, 86400].includes(windowSeconds) ? windowSeconds : 3600,
    trendHours: TREND_WINDOWS.some((hours) => hours === trendHours) ? trendHours : 24,
    selectedHour: params.has('trend_hour') && Number.isSafeInteger(hour) && hour > 0 ? hour : null,
    alertSignal: HEALTH_SIGNALS.some((signal) => signal === alertSignal) ? alertSignal : '',
    alertPage,
    direction,
  }
}

export function selectHealthDirection(params: URLSearchParams, direction: HealthDirection | null) {
  return selectConnectionSearch(params, direction)
}

export function clearHealthScope(params: URLSearchParams, scope: 'account_id' | 'device_id' | 'all' = 'all') {
  const next = selectHealthDirection(params, null)
  next.delete('page')
  next.delete('alert_page')
  if (scope === 'all' || scope === 'account_id') { next.delete('account_id'); next.delete('user_id') }
  if (scope === 'all' || scope === 'device_id') next.delete('device_id')
  return next
}

export function summarizeTrends(buckets: TrendBucket[]) {
  const totals = buckets.reduce((sum, bucket) => ({
    samples: sum.samples + bucket.accepted_observation_samples,
    direct: sum.direct + bucket.direct_observation_samples,
    relay: sum.relay + bucket.relay_observation_samples,
    noPath: sum.noPath + bucket.no_path_observation_samples,
    switches: sum.switches + bucket.path_switches,
    failures: sum.failures + bucket.direct_failures + bucket.relay_failures,
    rttSamples: sum.rttSamples + bucket.validation_rtt_samples,
  }), { samples: 0, direct: 0, relay: 0, noPath: 0, switches: 0, failures: 0, rttSamples: 0 })
  return { ...totals, directShare: totals.samples > 0 ? totals.direct / totals.samples : null }
}

// Missing P95 with RTT samples means the percentile is in the overflow bucket,
// not a zero-millisecond reading. Missing RTT samples must leave a chart gap.
export function bucketP95(bucket: TrendBucket): { kind: 'empty' } | { kind: 'overflow' } | { kind: 'bound'; value: number } {
  if (bucket.validation_rtt_samples <= 0) return { kind: 'empty' }
  if (bucket.validation_rtt_p95_upper_bound_ms !== undefined) return { kind: 'bound', value: bucket.validation_rtt_p95_upper_bound_ms }
  return { kind: 'overflow' }
}

export function lineSegments(values: Array<number | null>, max: number, width = 640, height = 150) {
  const segments: Array<Array<[number, number]>> = []
  let current: Array<[number, number]> = []
  const ceiling = Math.max(1, max)
  values.forEach((value, index) => {
    if (value === null || !Number.isFinite(value)) {
      if (current.length) segments.push(current)
      current = []
      return
    }
    current.push([(index + 0.5) * width / Math.max(1, values.length), height - value / ceiling * height])
  })
  if (current.length) segments.push(current)
  return segments
}

/** Map an in-plot pointer to its hour; axis and legend clicks are not selections. */
export function trendBucketAt(x: number, width: number, buckets: number): number | null {
  if (!Number.isFinite(x) || width <= 0 || buckets <= 0 || x < 0 || x > width) return null
  return Math.min(buckets - 1, Math.floor(x / width * buckets))
}

/** Keep three readable, whole-number axis ticks for counts and milliseconds. */
export function trendAxisMax(value: number): number {
  if (!Number.isFinite(value) || value <= 2) return 2
  const step = 10 ** Math.floor(Math.log10(value / 2))
  return Math.ceil(value / (2 * step)) * 2 * step
}

/** Pointer coordinates are SVG-local, including its plot margins. */
export function trendPlotBucket(x: number, y: number, width: number, height: number, buckets: number): number | null {
  return Number.isFinite(y) && y >= 0 && y <= height ? trendBucketAt(x, width, buckets) : null
}
