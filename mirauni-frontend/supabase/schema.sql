-- ==============================================================================
-- 1. Enable Extensions
-- ==============================================================================
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- ==============================================================================
-- 2. Drop existing tables (Optional - use with caution)
-- ==============================================================================
-- DROP TABLE IF EXISTS messages;
-- DROP TABLE IF EXISTS conversations;
-- DROP TABLE IF EXISTS unlocks;
-- DROP TABLE IF EXISTS orders;
-- DROP TABLE IF EXISTS projects;
-- DROP TABLE IF EXISTS users;
-- DROP TABLE IF EXISTS articles;
-- DROP TABLE IF EXISTS sms_codes;
-- DROP TABLE IF EXISTS user_secrets;

-- ==============================================================================
-- 3. Create Tables
-- ==============================================================================

-- 3.1 users 用户表
CREATE TABLE users (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  phone VARCHAR(20) UNIQUE,          -- 手机号（唯一标识）
  wechat_openid VARCHAR(100),        -- 微信OpenID
  wechat_unionid VARCHAR(100),       -- 微信UnionID
  
  -- 公开信息
  username VARCHAR(50) UNIQUE,       -- 用户名
  avatar_url TEXT,                   -- 头像
  bio TEXT,                          -- 简介
  profession VARCHAR(50),            -- 职业
  position VARCHAR(50),              -- 职位
  location VARCHAR(50),              -- 所在地
  skills TEXT[],                     -- 技能标签
  experience_years INT,              -- 经验年限
  work_preference VARCHAR(20),       -- 全职/兼职
  social_links JSONB,                -- 社交链接 {github, bilibili, twitter...}
  
  -- 付费可见信息
  wechat_id VARCHAR(50),             -- 微信号
  email VARCHAR(100),                -- 邮箱
  
  -- 系统字段
  has_password BOOLEAN DEFAULT false, -- 是否已设置密码
  unlock_credits INT DEFAULT 0,      -- 解锁次数余额
  is_first_charge BOOLEAN DEFAULT true, -- 是否首充（用于首充优惠）
  role VARCHAR(20) DEFAULT 'user',   -- 角色: user/admin
  status VARCHAR(20) DEFAULT 'active', -- 状态
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- 3.2 projects 项目表
CREATE TABLE projects (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID REFERENCES users(id),
  
  -- 公开信息
  title VARCHAR(100) NOT NULL,       -- 标题
  summary VARCHAR(200),              -- 一句话简介
  category VARCHAR(50),              -- 分类
  roles_needed TEXT[],               -- 招募角色
  skills_required TEXT[],            -- 技能要求
  work_mode VARCHAR(20),             -- 远程/坐班
  cooperation_type VARCHAR(50),      -- 股权/薪酬/分成
  
  -- 可设置可见性
  description TEXT,                  -- 详细描述
  description_visible BOOLEAN DEFAULT true,
  background TEXT,                   -- 项目背景/由来
  background_visible BOOLEAN DEFAULT false,
  vision TEXT,                       -- 愿景
  vision_visible BOOLEAN DEFAULT false,
  team_info TEXT,                    -- 团队信息
  team_visible BOOLEAN DEFAULT false,
  demo_url TEXT,                     -- 演示链接
  demo_visible BOOLEAN DEFAULT false,
  
  -- 系统字段
  status VARCHAR(20) DEFAULT 'pending', -- pending/active/closed
  view_count INT DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- 3.3 unlocks 解锁记录表
CREATE TABLE unlocks (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID REFERENCES users(id),      -- 解锁者
  target_user_id UUID REFERENCES users(id), -- 被解锁者
  target_project_id UUID REFERENCES projects(id), -- 关联项目
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- 3.4 conversations 会话表
CREATE TABLE conversations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user1_id UUID REFERENCES users(id),
  user2_id UUID REFERENCES users(id),
  last_message_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(user1_id, user2_id)
);

-- 3.5 messages 消息表
CREATE TABLE messages (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id UUID REFERENCES conversations(id),
  from_user_id UUID REFERENCES users(id),
  to_user_id UUID REFERENCES users(id),
  content TEXT NOT NULL,
  is_read BOOLEAN DEFAULT false,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- 3.6 articles 学院文章表
CREATE TABLE articles (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  slug VARCHAR(100) UNIQUE,          -- URL别名
  title VARCHAR(200) NOT NULL,
  summary VARCHAR(500),              -- 文章摘要
  content TEXT,
  category VARCHAR(50),
  cover_url TEXT,
  author_id UUID REFERENCES users(id),
  status VARCHAR(20) DEFAULT 'draft',
  view_count INT DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- 3.7 orders 订单表
CREATE TABLE orders (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID REFERENCES users(id),
  order_no VARCHAR(50) UNIQUE,       -- 订单号
  amount INT NOT NULL,               -- 金额（分）
  credits INT NOT NULL,              -- 获得次数
  status VARCHAR(20) DEFAULT 'pending', -- pending/paid/failed
  pay_type VARCHAR(20),              -- wechat
  paid_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- 3.8 sms_codes 短信验证码表
CREATE TABLE sms_codes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  phone VARCHAR(20) NOT NULL UNIQUE,  -- 手机号（唯一，支持upsert）
  code VARCHAR(6) NOT NULL,          -- 验证码
  expires_at TIMESTAMPTZ NOT NULL,   -- 过期时间
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- 3.9 user_secrets 用户私密信息表 (仅服务端可见)
CREATE TABLE user_secrets (
  user_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  password_hash TEXT,                -- 用户自定义密码的哈希
  supabase_password TEXT,            -- Supabase Auth 的随机密码
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- 3.10 seo_url_push_queue 百度 URL 推送队列表
CREATE TABLE seo_url_push_queue (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  url TEXT NOT NULL,
  type TEXT NOT NULL CHECK (type IN ('project', 'article', 'developer')),
  source_id TEXT,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'processing', 'success', 'failed')),
  attempts INT NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  max_attempts INT NOT NULL DEFAULT 5 CHECK (max_attempts >= 1),
  last_error TEXT,
  response_body JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  pushed_at TIMESTAMPTZ
);

-- ==============================================================================
-- 4. Create Indexes
-- ==============================================================================
CREATE INDEX idx_messages_conversation ON messages(conversation_id, created_at);
CREATE INDEX idx_messages_unread ON messages(to_user_id, is_read) WHERE is_read = false;

-- seo_url_push_queue 索引
CREATE INDEX idx_seo_url_push_queue_status ON seo_url_push_queue(status);
CREATE INDEX idx_seo_url_push_queue_type ON seo_url_push_queue(type);
CREATE INDEX idx_seo_url_push_queue_source_id ON seo_url_push_queue(source_id);
CREATE INDEX idx_seo_url_push_queue_created_at ON seo_url_push_queue(created_at DESC);
CREATE INDEX idx_seo_url_push_queue_pushed_at ON seo_url_push_queue(pushed_at DESC);
CREATE INDEX idx_seo_url_push_queue_scan ON seo_url_push_queue(status, attempts, created_at);
CREATE UNIQUE INDEX idx_seo_url_push_queue_unique_url_pending ON seo_url_push_queue(url) WHERE status IN ('pending', 'processing');

-- ==============================================================================
-- 5. Enable Row Level Security (RLS)
-- ==============================================================================

-- 5.1 users RLS
ALTER TABLE users ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Public profiles are viewable by everyone"
  ON users FOR SELECT
  USING (true);

CREATE POLICY "Users can update own profile"
  ON users FOR UPDATE
  USING (auth.uid() = id);

-- 5.2 projects RLS
ALTER TABLE projects ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Active projects are viewable"
  ON projects FOR SELECT
  USING (status = 'active');

CREATE POLICY "Users can manage own projects"
  ON projects FOR ALL
  USING (auth.uid() = user_id);

-- 5.3 conversations RLS
ALTER TABLE conversations ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own conversations"
  ON conversations FOR SELECT
  USING (auth.uid() = user1_id OR auth.uid() = user2_id);

CREATE POLICY "Users can create conversations"
  ON conversations FOR INSERT
  WITH CHECK (auth.uid() = user1_id OR auth.uid() = user2_id);

-- 5.4 messages RLS
ALTER TABLE messages ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own messages"
  ON messages FOR SELECT
  USING (auth.uid() = from_user_id OR auth.uid() = to_user_id);

CREATE POLICY "Users can send messages"
  ON messages FOR INSERT
  WITH CHECK (auth.uid() = from_user_id);

CREATE POLICY "Recipients can update message status"
  ON messages FOR UPDATE
  USING (auth.uid() = to_user_id);

-- 5.5 user_secrets RLS
ALTER TABLE user_secrets ENABLE ROW LEVEL SECURITY;

-- 只有 Service Role 可以访问 user_secrets，普通用户无权限
CREATE POLICY "Service Role can manage user_secrets"
  ON user_secrets
  USING (false); 
  -- 这里 USING(false) 意味着任何用户（包括 admin 角色通过 API 访问）都无法直接访问。
  -- 只有通过 supabaseAdmin (Service Role) 客户端才能绕过 RLS。

-- 5.6 seo_url_push_queue RLS & Permissions
ALTER TABLE seo_url_push_queue ENABLE ROW LEVEL SECURITY;

-- 安全加固：撤销匿名用户与登录用户的所有访问权限
REVOKE ALL ON TABLE seo_url_push_queue FROM anon;
REVOKE ALL ON TABLE seo_url_push_queue FROM authenticated;

-- ==============================================================================
-- 9. Realtime Setup
-- ==============================================================================
-- Enable Realtime for messages table
alter publication supabase_realtime add table messages;

-- ==============================================================================
-- 6. Storage Buckets & Policies
-- ==============================================================================

-- 6.1 Create Buckets
INSERT INTO storage.buckets (id, name, public)
VALUES 
  ('avatars', 'avatars', true),      -- 用户头像（公开）
  ('projects', 'projects', true)     -- 项目图片（公开）
ON CONFLICT (id) DO NOTHING;

-- 6.2 Storage Policies
CREATE POLICY "Anyone can view public images"
  ON storage.objects FOR SELECT
  USING (bucket_id IN ('avatars', 'projects'));

CREATE POLICY "Users can upload own avatar"
  ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'avatars' AND
    auth.uid()::text = (storage.foldername(name))[1]
  );

CREATE POLICY "Users can upload project images"
  ON storage.objects FOR INSERT
  WITH CHECK (
    bucket_id = 'projects' AND
    auth.uid() IS NOT NULL
  );

-- ==============================================================================
-- 7. Functions & Triggers (Optional but recommended)
-- ==============================================================================

-- 7.1 Auto-update updated_at timestamp
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ language 'plpgsql';

CREATE TRIGGER update_users_updated_at BEFORE UPDATE ON users FOR EACH ROW EXECUTE PROCEDURE update_updated_at_column();
CREATE TRIGGER update_projects_updated_at BEFORE UPDATE ON projects FOR EACH ROW EXECUTE PROCEDURE update_updated_at_column();
CREATE TRIGGER update_articles_updated_at BEFORE UPDATE ON articles FOR EACH ROW EXECUTE PROCEDURE update_updated_at_column();
CREATE TRIGGER update_user_secrets_updated_at BEFORE UPDATE ON user_secrets FOR EACH ROW EXECUTE PROCEDURE update_updated_at_column();
-- 7.2 Dedicated updated_at trigger for seo_url_push_queue
CREATE OR REPLACE FUNCTION public.set_seo_url_push_queue_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS set_seo_url_push_queue_updated_at ON seo_url_push_queue;
CREATE TRIGGER set_seo_url_push_queue_updated_at
    BEFORE UPDATE ON seo_url_push_queue
    FOR EACH ROW
    EXECUTE FUNCTION public.set_seo_url_push_queue_updated_at();

-- ==============================================================================
-- 8. RPC Functions
-- ==============================================================================

-- 8.1 add_credits: 增加用户解锁次数（原子操作）
CREATE OR REPLACE FUNCTION add_credits(p_user_id UUID, p_credits INT)
RETURNS VOID AS $$
BEGIN
    UPDATE users
    SET unlock_credits = unlock_credits + p_credits,
        is_first_charge = false,
        updated_at = NOW()
    WHERE id = p_user_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 8.2 R1-01A: cross-instance, database-backed SMS verification/send rate limits.
CREATE TABLE IF NOT EXISTS public.auth_rate_limits (
  key text PRIMARY KEY,
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  window_started_at timestamptz NOT NULL DEFAULT now(),
  locked_until timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.auth_rate_limits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.auth_rate_limits FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.auth_rate_limits TO service_role;

CREATE OR REPLACE FUNCTION public.greatest_coalesce_timestamptz(a timestamptz, b timestamptz)
RETURNS timestamptz LANGUAGE sql IMMUTABLE AS $$ SELECT GREATEST(COALESCE(a, b), COALESCE(b, a)) $$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'sms_codes' AND column_name = 'verify_attempts'
  ) THEN
    INSERT INTO public.auth_rate_limits (key, attempts, window_started_at, locked_until, updated_at)
    SELECT 'verify_phone:' || phone,
           verify_attempts,
           COALESCE(created_at, now()),
           locked_until,
           now()
      FROM public.sms_codes
     WHERE verify_attempts > 0 OR locked_until IS NOT NULL
    ON CONFLICT (key) DO UPDATE
       SET attempts = GREATEST(public.auth_rate_limits.attempts, EXCLUDED.attempts),
           window_started_at = LEAST(public.auth_rate_limits.window_started_at, EXCLUDED.window_started_at),
           locked_until = public.greatest_coalesce_timestamptz(public.auth_rate_limits.locked_until, EXCLUDED.locked_until),
           updated_at = now();

    ALTER TABLE public.sms_codes DROP COLUMN IF EXISTS verify_attempts;
    ALTER TABLE public.sms_codes DROP COLUMN IF EXISTS locked_until;
  END IF;
END $$;

-- Delivery state for the exact code currently stored in sms_codes.
-- Default 'active' keeps the previously deployed application working until the
-- new application version is released.
CREATE TABLE IF NOT EXISTS public.sms_code_delivery (
  phone text NOT NULL,
  code text NOT NULL,
  expires_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('pending', 'active')),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (phone, code, expires_at)
);

ALTER TABLE public.sms_code_delivery ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.sms_code_delivery FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.sms_code_delivery TO service_role;

CREATE OR REPLACE FUNCTION public.activate_sms_code_delivery(
  p_phone text,
  p_code text,
  p_expires_at timestamptz
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE v_updated integer;
BEGIN
  UPDATE public.sms_code_delivery
     SET status = 'active'
   WHERE phone = p_phone AND code = p_code AND expires_at = p_expires_at AND status = 'pending';
  GET DIAGNOSTICS v_updated = ROW_COUNT;
  RETURN true; -- legacy rows without delivery state remain valid
END;
$$;

REVOKE ALL ON FUNCTION public.activate_sms_code_delivery(text, text, timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.activate_sms_code_delivery(text, text, timestamptz) TO service_role;

CREATE OR REPLACE FUNCTION public.verify_sms_code(
  p_phone text,
  p_code text,
  p_ip_hash text,
  p_consume boolean DEFAULT false,
  p_now timestamptz DEFAULT now(),
  p_max_attempts integer DEFAULT 5,
  p_ip_max_attempts integer DEFAULT 15,
  p_window_seconds integer DEFAULT 300
)
RETURNS TABLE(ok boolean, reason text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_phone_key text := 'verify_phone:' || p_phone;
  v_union_key text := 'verify_code:' || p_phone || ':' || p_ip_hash;
  v_ip_key text := 'verify_ip:' || p_ip_hash;
  v_phone public.auth_rate_limits%ROWTYPE;
  v_union public.auth_rate_limits%ROWTYPE;
  v_ip public.auth_rate_limits%ROWTYPE;
  v_code public.sms_codes%ROWTYPE;
  v_delivery_status text;
  v_phone_attempts integer;
  v_union_attempts integer;
  v_ip_attempts integer;
BEGIN
  INSERT INTO public.auth_rate_limits (key) VALUES (v_phone_key), (v_union_key), (v_ip_key)
  ON CONFLICT (key) DO NOTHING;

  SELECT * INTO v_phone FROM public.auth_rate_limits WHERE key = v_phone_key FOR UPDATE;
  SELECT * INTO v_union FROM public.auth_rate_limits WHERE key = v_union_key FOR UPDATE;
  SELECT * INTO v_ip FROM public.auth_rate_limits WHERE key = v_ip_key FOR UPDATE;

  IF v_phone.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_phone_key
     RETURNING * INTO v_phone;
  END IF;
  IF v_union.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_union_key
     RETURNING * INTO v_union;
  END IF;
  IF v_ip.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_ip_key
     RETURNING * INTO v_ip;
  END IF;

  IF v_phone.locked_until IS NOT NULL AND v_phone.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked'; RETURN;
  END IF;
  IF v_union.locked_until IS NOT NULL AND v_union.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked'; RETURN;
  END IF;
  IF v_ip.locked_until IS NOT NULL AND v_ip.locked_until > p_now THEN
    RETURN QUERY SELECT false, 'locked'; RETURN;
  END IF;

  SELECT * INTO v_code FROM public.sms_codes WHERE phone = p_phone FOR UPDATE;

  IF v_code.id IS NULL OR v_code.expires_at <= p_now OR v_code.code IS DISTINCT FROM p_code THEN
    UPDATE public.auth_rate_limits
       SET attempts = attempts + 1,
           locked_until = CASE WHEN attempts + 1 >= p_max_attempts
             THEN p_now + make_interval(secs => p_window_seconds) ELSE locked_until END,
           updated_at = p_now
     WHERE key = v_phone_key RETURNING attempts INTO v_phone_attempts;
    UPDATE public.auth_rate_limits
       SET attempts = attempts + 1,
           locked_until = CASE WHEN attempts + 1 >= p_max_attempts
             THEN p_now + make_interval(secs => p_window_seconds) ELSE locked_until END,
           updated_at = p_now
     WHERE key = v_union_key RETURNING attempts INTO v_union_attempts;
    UPDATE public.auth_rate_limits
       SET attempts = attempts + 1,
           locked_until = CASE WHEN attempts + 1 >= p_ip_max_attempts
             THEN p_now + make_interval(secs => p_window_seconds) ELSE locked_until END,
           updated_at = p_now
     WHERE key = v_ip_key RETURNING attempts INTO v_ip_attempts;

    IF v_phone_attempts >= p_max_attempts OR v_union_attempts >= p_max_attempts OR v_ip_attempts >= p_ip_max_attempts THEN
      RETURN QUERY SELECT false, 'locked';
    ELSE
      RETURN QUERY SELECT false, 'invalid';
    END IF;
    RETURN;
  END IF;

  SELECT status INTO v_delivery_status
    FROM public.sms_code_delivery
   WHERE phone = p_phone AND code = p_code AND expires_at = v_code.expires_at;

  IF v_delivery_status = 'pending' THEN
    RETURN QUERY SELECT false, 'invalid';
    RETURN;
  END IF;

  IF p_consume THEN
    DELETE FROM public.sms_codes WHERE phone = p_phone;
    DELETE FROM public.sms_code_delivery
     WHERE phone = p_phone AND code = p_code AND expires_at = v_code.expires_at;
    DELETE FROM public.auth_rate_limits WHERE key IN (v_phone_key, v_union_key);
  END IF;

  RETURN QUERY SELECT true, 'ok';
END;
$$;

REVOKE ALL ON FUNCTION public.verify_sms_code(text, text, text, boolean, timestamptz, integer, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.verify_sms_code(text, text, text, boolean, timestamptz, integer, integer, integer) TO service_role;

CREATE OR REPLACE FUNCTION public.reserve_sms_send(
  p_phone text,
  p_ip_hash text,
  p_now timestamptz DEFAULT now(),
  p_phone_cooldown_seconds integer DEFAULT 60,
  p_phone_max_per_hour integer DEFAULT 5,
  p_ip_max_per_hour integer DEFAULT 10,
  p_window_seconds integer DEFAULT 3600
)
RETURNS TABLE(allowed boolean, wait_seconds integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_phone_key text := 'send_phone:' || p_phone;
  v_ip_key text := 'send_ip:' || p_ip_hash;
  v_phone public.auth_rate_limits%ROWTYPE;
  v_ip public.auth_rate_limits%ROWTYPE;
  v_wait integer;
BEGIN
  INSERT INTO public.auth_rate_limits (key) VALUES (v_phone_key), (v_ip_key)
  ON CONFLICT (key) DO NOTHING;

  SELECT * INTO v_phone FROM public.auth_rate_limits WHERE key = v_phone_key FOR UPDATE;
  SELECT * INTO v_ip FROM public.auth_rate_limits WHERE key = v_ip_key FOR UPDATE;

  -- A freshly inserted counter has attempts = 0 and must not be treated as a prior send.
  v_wait := 0;
  IF v_phone.attempts > 0 THEN
    v_wait := ceil(extract(epoch FROM (v_phone.updated_at + make_interval(secs => p_phone_cooldown_seconds) - p_now)))::integer;
  END IF;
  IF v_wait > 0 THEN
    RETURN QUERY SELECT false, v_wait;
    RETURN;
  END IF;

  -- Independent phone window: 60s cooldown plus a conservative hourly cap.
  IF v_phone.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL
     WHERE key = v_phone_key
     RETURNING * INTO v_phone;
  END IF;

  IF v_phone.attempts >= p_phone_max_per_hour THEN
    v_wait := ceil(extract(epoch FROM (v_phone.window_started_at + make_interval(secs => p_window_seconds) - p_now)))::integer;
    RETURN QUERY SELECT false, GREATEST(v_wait, 1);
    RETURN;
  END IF;

  IF v_ip.locked_until IS NOT NULL AND v_ip.locked_until > p_now THEN
    v_wait := ceil(extract(epoch FROM (v_ip.locked_until - p_now)))::integer;
    RETURN QUERY SELECT false, v_wait;
    RETURN;
  END IF;

  IF v_ip.window_started_at + make_interval(secs => p_window_seconds) <= p_now THEN
    UPDATE public.auth_rate_limits
       SET attempts = 0, window_started_at = p_now, locked_until = NULL, updated_at = p_now
     WHERE key = v_ip_key
     RETURNING * INTO v_ip;
  END IF;

  IF v_ip.attempts >= p_ip_max_per_hour THEN
    UPDATE public.auth_rate_limits
       SET locked_until = p_now + make_interval(secs => p_window_seconds), updated_at = p_now
     WHERE key = v_ip_key;
    RETURN QUERY SELECT false, p_window_seconds;
    RETURN;
  END IF;

  UPDATE public.auth_rate_limits
     SET attempts = attempts + 1, locked_until = NULL, updated_at = p_now
   WHERE key = v_phone_key;
  UPDATE public.auth_rate_limits
     SET attempts = attempts + 1, updated_at = p_now
   WHERE key = v_ip_key;

  RETURN QUERY SELECT true, 0;
END;
$$;

REVOKE ALL ON FUNCTION public.reserve_sms_send(text, text, timestamptz, integer, integer, integer, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_sms_send(text, text, timestamptz, integer, integer, integer, integer) TO service_role;

-- No release RPC: a reservation is consumed conservatively. A failed send never
-- rolls back counters that may belong to other concurrent requests.