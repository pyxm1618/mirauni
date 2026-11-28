import crypto from 'crypto'
import { serverSupabaseServiceRole } from '#supabase/server'
import { sendTencentSms } from '~/server/utils/tencent-sms'
import {
    activateSmsCodeDelivery,
    getTrustedClientIp,
    hashRateLimitIp,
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
    const ipHash = hashRateLimitIp(getTrustedClientIp(event))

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

    // Delivery state is written first: a code without an active delivery record
    // can never authenticate. Legacy rows without delivery state remain valid.
    const { error: deliveryError } = await supabaseAdmin
        .from('sms_code_delivery')
        .upsert({
            phone,
            code,
            expires_at: expiresAt,
            status: 'pending'
        }, {
            onConflict: 'phone,code,expires_at'
        })

    if (deliveryError) {
        console.error('创建验证码发送状态失败:', deliveryError)
        throw createError({
            statusCode: 500,
            message: '发送验证码失败，请稍后重试'
        })
    }

    const { error: saveError } = await supabaseAdmin
        .from('sms_codes')
        .upsert({
            phone,
            code,
            expires_at: expiresAt,
            created_at: new Date().toISOString()
        }, {
            onConflict: 'phone'
        })

    if (saveError) {
        // Conservative: reservation stays consumed. No rollback that could
        // incorrectly credit another concurrent request.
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

    // Isolated tests mock SMS; no real phone number is contacted here.
    const sent = await sendTencentSms({ phone, code })

    if (!sent) {
        // Leave the delivery state pending. Never delete or reactivate a code
        // on a failed/timeout path, and never touch another request's code.
        throw createError({
            statusCode: 500,
            message: '短信发送失败，请稍后重试'
        })
    }

    // Activation is exact-match only: a delayed success cannot reactivate a
    // code that has since been replaced by a newer send.
    await activateSmsCodeDelivery(supabaseAdmin, { phone, code, expiresAt })

    return {
        success: true,
        message: '验证码已发送'
    }
})
