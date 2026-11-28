import crypto from 'crypto'
import { isIP } from 'node:net'
import { getHeaders, getRequestIP } from 'h3'

// supabase-js rpc() returns a thenable PostgREST builder, not a plain Promise.
type SupabaseLike = {
  rpc: (fn: string, params: Record<string, unknown>) => any
}

export interface SmsVerificationVerdict {
  ok: boolean
  reason: 'ok' | 'invalid' | 'locked'
}

export interface SmsSendReservation {
  allowed: boolean
  wait_seconds: number | null
}

function firstRow(data: any): any {
  if (Array.isArray(data)) return data[0] ?? null
  return data ?? null
}

export function normalizeRateLimitIp(value: unknown): string | null {
  if (typeof value !== 'string') return null
  let candidate = value.trim()
  if (!candidate) return null

  if (candidate.startsWith('[')) {
    const end = candidate.indexOf(']')
    if (end === -1) return null
    candidate = candidate.slice(1, end)
  } else if (candidate.includes(':') && candidate.split(':').length === 2) {
    candidate = candidate.split(':')[0]
  }

  const version = isIP(candidate)
  if (version === 4) return candidate
  if (version === 6) {
    // WHATWG URL canonicalizes equivalent IPv6 spellings and IPv4-mapped forms.
    try {
      const normalized = new URL(`http://[${candidate}]/`).hostname.slice(1, -1).toLowerCase()
      const mapped = normalized.match(/^::ffff:([0-9a-f]{1,4}):([0-9a-f]{1,4})$/)
      if (mapped) {
        const high = Number.parseInt(mapped[1], 16)
        const low = Number.parseInt(mapped[2], 16)
        return [high >> 8, high & 0xff, low >> 8, low & 0xff].join('.')
      }
      return normalized
    } catch {
      return null
    }
  }
  return null
}

/**
 * Vercel overwrites x-forwarded-for (and sets x-real-ip identically) from the
 * TCP connection, so those headers are only trusted when running on Vercel.
 * Direct Node/Nitro connections use the socket IP and ignore client headers.
 */
export function getTrustedClientIp(event: any): string {
  const onVercel = process.env.VERCEL === '1' || Boolean(process.env.VERCEL_ENV)
  if (onVercel) {
    const headers = getHeaders(event)
    const firstHop = (value: unknown): string | null =>
      typeof value === 'string' ? value.split(',')[0].trim() : null

    for (const candidate of [
      firstHop(headers['x-forwarded-for']),
      firstHop(headers['x-vercel-forwarded-for']),
      headers['x-real-ip']
    ]) {
      const ip = normalizeRateLimitIp(candidate)
      if (ip) return ip
    }
  }

  return normalizeRateLimitIp(getRequestIP(event)) || '0.0.0.0'
}

/** IP only leaves the server as an HMAC digest, never as a rate-limit key in clear text. */
export function hashRateLimitIp(rawIp: string): string {
  const config = useRuntimeConfig()
  const secret = config.ipHashSecret || process.env.JWT_SECRET || (process.dev ? 'dev-only-ip-rate-limit-secret' : '')
  if (!secret) {
    throw createError({ statusCode: 503, message: '安全配置缺失，无法处理请求' })
  }
  return crypto.createHmac('sha256', secret).update(rawIp).digest('hex')
}

export async function verifySmsCode(
  supabase: SupabaseLike,
  params: {
    phone: string
    code: string
    ipHash: string
    consume: boolean
  }
): Promise<SmsVerificationVerdict> {
  const { data, error } = await supabase.rpc('verify_sms_code', {
    p_phone: params.phone,
    p_code: params.code,
    p_ip_hash: params.ipHash,
    p_consume: params.consume,
    p_now: new Date().toISOString()
  })

  if (error) {
    console.error('[AUTH] verify_sms_code RPC failed:', error)
    throw createError({ statusCode: 500, message: '验证码校验服务暂时不可用' })
  }

  const row = firstRow(data)
  if (!row || typeof row.ok !== 'boolean') {
    throw createError({ statusCode: 500, message: '验证码校验服务返回异常' })
  }

  return { ok: row.ok, reason: row.reason || (row.ok ? 'ok' : 'invalid') }
}

export async function reserveSmsSend(
  supabase: SupabaseLike,
  params: { phone: string; ipHash: string }
): Promise<SmsSendReservation> {
  const { data, error } = await supabase.rpc('reserve_sms_send', {
    p_phone: params.phone,
    p_ip_hash: params.ipHash,
    p_now: new Date().toISOString()
  })

  if (error) {
    console.error('[AUTH] reserve_sms_send RPC failed:', error)
    throw createError({ statusCode: 500, message: '验证码发送服务暂时不可用' })
  }

  const row = firstRow(data)
  if (!row || typeof row.allowed !== 'boolean') {
    throw createError({ statusCode: 500, message: '验证码发送服务返回异常' })
  }

  return { allowed: row.allowed, wait_seconds: row.wait_seconds ?? null }
}

export async function publishSmsCodeDelivery(
  supabase: SupabaseLike,
  params: { phone: string; code: string; expiresAt: string }
): Promise<void> {
  const { data, error } = await supabase.rpc('publish_sms_code_delivery', {
    p_phone: params.phone,
    p_code: params.code,
    p_expires_at: params.expiresAt
  })

  if (error || data !== true) {
    console.error('[AUTH] publish_sms_code_delivery RPC failed:', error ?? data)
    throw createError({ statusCode: 500, message: '验证码状态更新失败，请稍后重试' })
  }
}
