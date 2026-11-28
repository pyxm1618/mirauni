import crypto from 'crypto'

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

export async function releaseSmsSend(
  supabase: SupabaseLike,
  params: { phone: string; ipHash: string }
): Promise<void> {
  const { error } = await supabase.rpc('release_sms_send', {
    p_phone: params.phone,
    p_ip_hash: params.ipHash
  })

  if (error) {
    console.error('[AUTH] release_sms_send RPC failed:', error)
  }
}
