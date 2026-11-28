import crypto from 'crypto'
import { serverSupabaseServiceRole } from '#supabase/server'
import { sendTencentSms } from '~/server/utils/tencent-sms'
import {
    getTrustedClientIp,
    hashRateLimitIp,
    publishSmsCodeDelivery,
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

    // A pending code lives only in the delivery table. It is invisible to both
    // the old and new authentication readers until the exact publish step.
    const { error: deliveryError } = await supabaseAdmin
        .from('sms_code_delivery')
        .upsert({
            phone,
            code,
            expires_at: expiresAt,
            status: 'pending'
        }, {
            onConflict: 'phone'
        })

    if (deliveryError) {
        console.error('创建验证码发送状态失败:', deliveryError)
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
        // Leave the pending row in place. A later send replaces it by phone;
        // a delayed failure can never delete another request's code.
        throw createError({
            statusCode: 500,
            message: '短信发送失败，请稍后重试'
        })
    }

    // Exact atomic publish: false means this request was superseded or
    // consumed. Never report success for an unactivated code.
    await publishSmsCodeDelivery(supabaseAdmin, { phone, code, expiresAt })

    return {
        success: true,
        message: '验证码已发送'
    }
})
