/**
 * 重置密码 API (忘记密码流程)
 * POST /api/auth/reset-password
 * Body: { phone: string, code: string, newPassword: string }
 */
import { serverSupabaseServiceRole } from '#supabase/server'
import { getRequestIP } from 'h3'
import { hashPassword } from '../../utils/password'
import { hashRateLimitIp, verifySmsCode } from '~/server/utils/auth-rate-limit'

export default defineEventHandler(async (event) => {
    const { phone, code, newPassword } = await readBody(event)

    if (!phone || !/^1[3-9]\d{9}$/.test(phone) || !code || !/^\d{6}$/.test(code) || !newPassword) {
        throw createError({
            statusCode: 400,
            message: '参数不完整或格式错误'
        })
    }

    if (newPassword.length < 6) {
        throw createError({
            statusCode: 400,
            message: '密码长度至少为6位'
        })
    }

    const supabaseAdmin = serverSupabaseServiceRole(event)

    // 1. 原子校验并消费验证码，错误计数持久化在数据库中。
    const ip = getRequestIP(event, { xForwardedFor: true }) || '127.0.0.1'
    const ipHash = hashRateLimitIp(ip)

    // 开发模式支持万能验证码
    const isDevMasterCode = process.dev && code === '888888'

    if (!isDevMasterCode) {
        const verdict = await verifySmsCode(supabaseAdmin, {
            phone,
            code,
            ipHash,
            consume: true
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

    // 2. 查找用户
    const { data: user } = await supabaseAdmin
        .from('users')
        .select('*')
        .eq('phone', phone)
        .single()

    if (!user || !user.id || user.id === 'undefined') {
        throw createError({
            statusCode: 400,
            message: '用户不存在'
        })
    }

    // 3. 更新密码哈希
    const hashedPassword = await hashPassword(newPassword)
    
    // 确保 secret 存在
    // 仅更新存在的 secret 并确认受影响行数
    const { data: secretData, error: secretError } = await supabaseAdmin
        .from('user_secrets')
        .update({ password_hash: hashedPassword })
        .eq('user_id', user.id)
        .select('user_id')
    
    if (secretError || !secretData || secretData.length === 0) {
        console.error('重置密码失败 (user_secrets):', secretError, secretData)
        throw createError({
            statusCode: 500,
            message: '重置密码失败，用户凭证不存在或不可更新'
        })
    }

    // 4. 更新 users.has_password
    const { data: userData, error: userError } = await supabaseAdmin
        .from('users')
        .update({ has_password: true })
        .eq('id', user.id)
        .select('id')

    if (userError || !userData || userData.length === 0) {
        console.error('更新用户状态失败:', userError, userData)
        throw createError({
            statusCode: 500,
            message: '密码已修改，但账户状态同步失败，请尝试重新登录'
        })
    }

    // 5. 验证码已在步骤 1 原子消费，无需二次删除或清理内存计数。

    return {
        success: true,
        message: '密码重置成功，请使用新密码登录'
    }
})
