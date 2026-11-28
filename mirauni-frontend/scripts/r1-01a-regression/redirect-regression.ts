import assert from 'node:assert/strict'
import { resolveAuthRedirect } from '../../utils/auth-redirect'

const prod = { siteUrl: 'https://mirauni.com', planUrl: 'https://plan.mirauni.com', isDev: false }
const dev = { siteUrl: 'http://localhost:3000', planUrl: 'http://localhost:3001', isDev: true }

// Legal targets: 小概率 internal paths and the known 钱途 origin.
assert.deepEqual(resolveAuthRedirect('/me?tab=projects', prod), { kind: 'internal', path: '/me?tab=projects' })
assert.deepEqual(resolveAuthRedirect('%2Fprojects%2Fabc', prod), { kind: 'internal', path: '/projects/abc' })
assert.deepEqual(resolveAuthRedirect('https://mirauni.com/me', prod), { kind: 'internal', path: '/me' })
assert.deepEqual(
  resolveAuthRedirect('https%3A%2F%2Fplan.mirauni.com%2Fdashboard', { ...prod, fromPlan: true }),
  { kind: 'external', url: 'https://plan.mirauni.com' }
)
assert.deepEqual(
  resolveAuthRedirect('http%3A%2F%2Flocalhost%3A3001%2Fdashboard', { ...dev, fromPlan: true }),
  { kind: 'external', url: 'http://localhost:3001' }
)

// Illegal targets: arbitrary schemes, hosts, lookalikes, protocol downgrade.
for (const bad of [
  'javascript:alert(1)',
  'data:text/html,<script>alert(1)</script>',
  '//evil.example.com/path',
  'https://evil.example.com',
  'https://mirauni.com.evil.example.com',
  'http://plan.mirauni.com/dashboard',
  'https://plan.mirauni.com.evil.example.com',
  '/\\evil.example.com',
  'ftp://mirauni.com/x'
]) {
  assert.equal(resolveAuthRedirect(bad, prod), null, `should reject ${bad}`)
}

console.log('PASS redirect regression: 5 legal targets allowed, 9 illegal targets rejected')
