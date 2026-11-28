/**
 * 认证初始化插件
 *
 * 功能：
 * 1. 初始化用户状态
 * 2. 监听 Supabase 认证状态变化
 *
 * R1-01A / #18: 移除了历史 wechat_session URL 注入入口。
 * 生产微信回调由服务端直接写入 Supabase session cookie，不再通过 URL 传递 token。
 */
import { useAuthStore } from '~/stores/auth'

export default defineNuxtPlugin(async () => {
    // 仅在客户端执行
    if (process.server) return

    const supabase = useSupabaseClient()
    const authStore = useAuthStore()

    // 初始化用户状态
    await authStore.init()

    // 监听认证状态变化
    supabase.auth.onAuthStateChange(async (event, session) => {
        if (event === 'SIGNED_OUT') {
            authStore.setUser(null)
        } else if (event === 'SIGNED_IN' && session) {
            await authStore.fetchUser(session.user.id)
        } else if (event === 'TOKEN_REFRESHED' && session) {
            // Token 刷新后重新获取用户信息
            await authStore.fetchUser(session.user.id)
        }
    })
})
