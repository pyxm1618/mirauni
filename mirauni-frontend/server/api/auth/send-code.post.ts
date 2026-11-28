import crypto from 'crypto'
import { getRequestIP } from 'h3'
import { serverSupabaseServiceRole } from '#supabase/server'
import { sendTencentSms } from '~/server/utils/tencent-sms'
import {
    hashRateLimitIp,
    releaseSmsSend,
    reserveSmsSend
} from '~/server/utils/auth-rate-limit'

export default defineEventHandler(async (event) => {
    const { phone } = await readBody(event)

    if (!phone || !/^1[3-9]\d{9}$/.test(phone)) {
        throw createError({
            statusCode: 400,
            message: '请输入正确的手机号'
        })
    }

    const supabaseAdmin = serverSupabaseServiceRole(event)
    const ip = getRequestIP(event, { xForwardedFor: true }) || '127.0.0.1'
    const ipHash = hashRateLimitIp(ip)

    // Database-backed reservation: survives process restarts and is atomic across instances.
    const reservation = await reserveSmsSend(supabaseAdmin, { phone, ipHash })
    if (!reservation.allowed) {
        throw createError({
            statusCode: 429,
            message: `请求过于频繁，请${reservation.wait_seconds ?? 60}秒后再试`
        })
    }

    const code = crypto.randomInt(100000, 1000000).toString()
    const expiresAt = new Date(Date.now() + 5 * 60 * 1000).toISOString()

    const { error: saveError } = await supabaseAdmin
        .from('sms_codes')
        .upsert({
            phone,
            code,
            expires_at: expiresAt,
            created_at: new Date().toISOString(),
            verify_attempts: 0,
            locked_until: null
        }, {
            onConflict: 'phone'
        })

    if (saveError) {
        await releaseSmsSend(supabaseAdmin, { phone, ipHash })
        console.error('保存验证码失败:', saveError)
        throw createError({
            statusCode: 500,
            message: '发送验证码失败，请稍后重试'
        })
    }

    if (process.dev) {
        console.log(`\n========================================`)
        console.log(`[DEV] 短信验证码`)
        console.log(`手机号: ${phone}`)
        console.log(`验证码: ${code}`)
        console.log(`有效期: 5分钟`)
        console.log(`========================================\n`)
    }

    // In this isolated test environment SMS is mocked; no real phone number is contacted.
    const sent = await sendTencentSms({ phone, code })

    if (!sent && !process.dev) {
        await releaseSmsSend(supabaseAdmin, { phone, ipHash })
        throw createError({
            statusCode: 500,
            message: '短信发送失败，请稍后重试'
        })
    }

    return {
        success: true,
        message: '验证码已发送'
    }
})
