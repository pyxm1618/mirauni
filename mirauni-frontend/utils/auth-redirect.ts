export type AuthRedirectTarget =
  | { kind: 'internal'; path: string }
  | { kind: 'external'; url: string }

interface AuthRedirectOptions {
  fromPlan?: boolean
  siteUrl?: string
  planUrl?: string
  isDev?: boolean
}

function decodeOnce(value: string): string {
  try {
    return decodeURIComponent(value)
  } catch {
    return value
  }
}

function internalPath(value: string, base: URL): AuthRedirectTarget | null {
  if (!value.startsWith('/') || value.startsWith('//') || value.includes('\\')) return null
  try {
    const parsed = new URL(value, base)
    if (parsed.origin !== base.origin) return null
    return { kind: 'internal', path: `${parsed.pathname}${parsed.search}${parsed.hash}` }
  } catch {
    return null
  }
}

/**
 * R1-01A / #19: resolve a post-login redirect without trusting arbitrary hosts or schemes.
 * - Internal relative paths keep the existing 小概率 navigation behavior.
 * - Only the known 钱途 origin is accepted as a cross-site target.
 * - Everything else (javascript:, protocol-relative, lookalike hosts, http downgrade) is rejected.
 */
export function resolveAuthRedirect(
  raw: unknown,
  options: AuthRedirectOptions = {}
): AuthRedirectTarget | null {
  if (typeof raw !== 'string' || !raw) return null

  const siteUrl = options.siteUrl || 'https://mirauni.com'
  const planUrl = options.planUrl || (options.isDev ? 'http://localhost:3001' : 'https://plan.mirauni.com')
  let base: URL
  let trustedPlan: URL
  try {
    base = new URL(siteUrl)
    trustedPlan = new URL(planUrl)
  } catch {
    return null
  }

  const candidate = decodeOnce(raw)
  const internal = internalPath(candidate, base)
  if (internal) return internal

  let parsed: URL
  try {
    parsed = new URL(candidate)
  } catch {
    return null
  }

  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return null

  if (parsed.origin === trustedPlan.origin) {
    // Preserve the existing SSO handoff: land on 钱途, never forward a bearer token in the URL.
    return { kind: 'external', url: parsed.origin }
  }

  if (parsed.origin === base.origin) {
    return internalPath(`${parsed.pathname}${parsed.search}${parsed.hash}`, base)
  }

  return null
}
