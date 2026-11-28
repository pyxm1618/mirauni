import assert from 'node:assert/strict'
import { normalizeRateLimitIp } from '../../server/utils/auth-rate-limit'

assert.equal(
  normalizeRateLimitIp('2001:0db8:0000:0000:0000:0000:0000:0001'),
  normalizeRateLimitIp('2001:db8::1')
)
assert.equal(normalizeRateLimitIp('192.0.2.44'), '192.0.2.44')
assert.equal(normalizeRateLimitIp('::ffff:192.0.2.44'), '192.0.2.44')
assert.equal(normalizeRateLimitIp('192.0.2.44:443'), '192.0.2.44')
assert.equal(normalizeRateLimitIp('::ffff:c000:22c'), '192.0.2.44')
assert.equal(normalizeRateLimitIp(''), null)
assert.equal(normalizeRateLimitIp('not-an-ip'), null)

console.log('PASS IP normalization: IPv6 forms and IPv4-mapped IPv6 converge')
