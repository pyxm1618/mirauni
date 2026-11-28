/**
 * 校验重置密码验证码有效性接口 (仅预检, 不消费验证码)
 * POST /api/auth/check-reset-code
 * Body: { phone: string, code: string }
 */
import { getRequestIP } from 'h3'
import { serverSupabaseServiceRole } from '#supabase/server'
import { hashRateLimitIp, verifySmsCode } from '~/server/utils/auth-rate-limit'

export default defineEventHandler(async (event) => {
    const { phone, code } = await readBody(event)

    if (!phone || !/^1[3-9]\d{9}$/.test(phone) || !code || !/^\d{6}$/.test(code)) {
        throw createError({
            statusCode: 400,
            message: '验证码错误或已过期'
        })
    }

    const ip = getRequestIP(event, { xForwardedFor: true }) || '127.0.0.1'
    const ipHash = hashRateLimitIp(ip)
    const supabaseAdmin = serverSupabaseServiceRole(event)

    const isDevMasterCode = process.dev && code === '888888'
    if (!isDevMasterCode) {
        // p_consume=false: invalid attempts are persisted, but a valid code is not deleted.
        const verdict = await verifySmsCode(supabaseAdmin, {
            phone,
            code,
            ipHash,
            consume: false
        })

        if (!verdict.ok) {
            throw createError({
                statusCode: verdict.reason === 'locked' ? 429 : 400,
                message: verdict.reason === 'locked'
                    ? '尝试次数过多，请 5 分钟后再试'
                    : '验证码错误或已过期'
            })
        }
    }

    return {
        success: true,
        message: '验证码验证通过'
    }
})
