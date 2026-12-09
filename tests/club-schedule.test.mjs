// Pruebas de lib/dynasty/club-schedule.ts: horario de atencion semanal del club y bloqueos.
// El club no tenia forma de configurar booking_availability_rules ni booking_blackouts desde la
// app (auditoria 2026-12-09). Se corren con: npm test
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { DEFAULT_WEEK, weekFromRules, validateWeek, rulesForBookables, blackoutRange, scheduleIsUniform } from '../lib/dynasty/club-schedule.ts'

test('sin reglas guardadas se propone lunes a domingo 6:00-22:00', () => {
  const week = weekFromRules([])
  assert.equal(week.length, 7)
  assert.ok(week.every((d) => d.open && d.start === '06:00' && d.end === '22:00'))
  assert.deepEqual(week, DEFAULT_WEEK)
})

test('reglas guardadas se leen por dia; los dias sin regla quedan cerrados', () => {
  const week = weekFromRules([
    { day_of_week: 1, start_time: '07:00:00', end_time: '21:30:00', is_available: true },
    { day_of_week: 6, start_time: '08:00:00', end_time: '14:00:00', is_available: true },
  ])
  const monday = week.find((d) => d.day === 1)
  const sunday = week.find((d) => d.day === 0)
  assert.deepEqual(monday, { day: 1, open: true, start: '07:00', end: '21:30' })
  assert.equal(sunday.open, false)
})

test('validacion: al menos un dia abierto y cierre despues de apertura', () => {
  assert.equal(validateWeek(DEFAULT_WEEK), null)
  assert.equal(validateWeek(DEFAULT_WEEK.map((d) => ({ ...d, open: false }))), 'errNoOpenDay')
  assert.equal(validateWeek(DEFAULT_WEEK.map((d) => (d.day === 2 ? { ...d, end: '05:00' } : d))), 'errHours')
})

test('una fila por dia abierto y por cancha, en hora de Colombia', () => {
  const week = DEFAULT_WEEK.map((d) => (d.day === 0 ? { ...d, open: false } : d))
  const rows = rulesForBookables(week, ['a', 'b'])
  assert.equal(rows.length, 12)
  assert.deepEqual(rows[0], { bookable_id: 'a', day_of_week: 1, start_time: '06:00', end_time: '22:00', timezone: 'America/Bogota', is_available: true })
})

test('bloqueo: fecha y horas locales de Colombia a timestamps; rango invalido -> null', () => {
  assert.deepEqual(blackoutRange('2027-01-15', '18:00', '20:00'), {
    starts_at: '2027-01-15T23:00:00.000Z',
    ends_at: '2027-01-16T01:00:00.000Z',
  })
  assert.equal(blackoutRange('2027-01-15', '20:00', '18:00'), null)
  assert.equal(blackoutRange('', '18:00', '20:00'), null)
})

test('aviso si las canchas tienen horarios distintos o partidos (el editor los reemplazaria)', () => {
  const r = (bookable_id, day_of_week, start_time, end_time) => ({ bookable_id, day_of_week, start_time, end_time, is_available: true })
  assert.equal(scheduleIsUniform([], ['a', 'b']), true)
  assert.equal(scheduleIsUniform([r('a', 1, '06:00:00', '22:00:00'), r('b', 1, '06:00:00', '22:00:00')], ['a', 'b']), true)
  assert.equal(scheduleIsUniform([r('a', 1, '06:00:00', '22:00:00'), r('b', 1, '08:00:00', '22:00:00')], ['a', 'b']), false)
  assert.equal(scheduleIsUniform([r('a', 1, '06:00:00', '22:00:00')], ['a', 'b']), false)
  assert.equal(scheduleIsUniform([r('a', 1, '06:00:00', '12:00:00'), r('a', 1, '16:00:00', '22:00:00')], ['a']), false)
})
