/**
 * 微信绑定手机号遗留入口 — 已安全下线。
 *
 * 生产微信回调现在由 /api/auth/wechat/callback 直接验证微信 code、
 * 创建/登录账号并通过 Supabase session cookie 交接身份；此接口不再有合法生产调用者。
 * 保留路由并固定返回 HTTP 410，防止任何客户端提交的 openid 被当作可信身份建立账号关联。
 */
export default defineEventHandler((event) => {
    setResponseStatus(event, 410)

    // Keep the historical response shape so legacy clients fail closed without a type break.
    const disabledSession: null | {
        access_token: string
        refresh_token: string
        expires_at?: number
    } = null

    return {
        success: false,
        message: '该绑定入口已停用，请使用微信登录或手机号登录',
        user: null as any,
        session: disabledSession
    }
})
