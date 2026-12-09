// Pruebas de lib/dynasty/club-income.ts: resumen de ingresos del club a partir de las filas de
// get_club_bookings (cobrado real segun payment_records, no booking_payment_records).
// Se corren con: npm test
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { summarizeClubIncome, upcomingClubBookings } from '../lib/dynasty/club-income.ts'

const now = new Date('2027-01-20T15:00:00Z')
const row = (over) => ({
  booking_id: 'b' + Math.random(), bookable_title: 'Cancha 1', starts_at: '2027-01-21T23:00:00Z',
  status: 'confirmed', payment_status: 'paid', amount: 100000, currency_code: 'COP',
  amount_paid: 100000, paid_at: '2027-01-15T12:00:00Z', payment_provider: 'wompi', player_name: 'Ana', ...over,
})

test('suma lo cobrado, lo de este mes y lo pendiente; ignora canceladas para "por cobrar"', () => {
  const s = summarizeClubIncome([
    row({}),
    row({ amount_paid: 50000, paid_at: '2026-12-20T12:00:00Z' }),
    row({ status: 'pending', payment_status: 'pending', amount_paid: 0, paid_at: null }),
    row({ status: 'cancelled', payment_status: 'pending', amount_paid: 0, paid_at: null }),
    row({ status: 'expired', payment_status: 'pending', amount_paid: 0, paid_at: null }),
  ], now)
  assert.equal(s.collected, 150000)
  assert.equal(s.thisMonth, 100000)
  assert.equal(s.pending, 150000) // 100000 de la reserva pendiente + 50000 que faltan de la pagada a medias
  assert.equal(s.paidBookings, 2)
  assert.equal(s.currency, 'COP')
})

test('pagos recientes: solo filas con dinero cobrado, de la mas nueva a la mas vieja, maximo 8', () => {
  const rows = Array.from({ length: 12 }, (_, i) => row({ paid_at: `2027-01-${String(i + 1).padStart(2, '0')}T12:00:00Z` }))
  rows.push(row({ amount_paid: 0, paid_at: null, payment_status: 'pending', status: 'pending' }))
  const s = summarizeClubIncome(rows, now)
  assert.equal(s.recent.length, 8)
  assert.equal(s.recent[0].paid_at, '2027-01-12T12:00:00Z')
  assert.ok(s.recent.every((r) => Number(r.amount_paid) > 0))
})

test('sin filas no rompe y usa COP', () => {
  const s = summarizeClubIncome([], now)
  assert.deepEqual([s.collected, s.thisMonth, s.pending, s.paidBookings, s.currency, s.recent.length], [0, 0, 0, 0, 'COP', 0])
})

test('agenda: solo reservas vigentes y proximas, ordenadas por hora', () => {
  const rows = [
    row({ booking_id: 'tarde', starts_at: '2027-01-22T23:00:00Z', ends_at: '2027-01-23T00:30:00Z' }),
    row({ booking_id: 'pronto', starts_at: '2027-01-20T16:00:00Z', ends_at: '2027-01-20T17:30:00Z', status: 'pending' }),
    row({ booking_id: 'ayer', starts_at: '2027-01-19T16:00:00Z', ends_at: '2027-01-19T17:30:00Z' }),
    row({ booking_id: 'cancelada', starts_at: '2027-01-21T16:00:00Z', ends_at: '2027-01-21T17:30:00Z', status: 'cancelled' }),
    row({ booking_id: 'vencida', starts_at: '2027-01-21T18:00:00Z', ends_at: '2027-01-21T19:30:00Z', status: 'expired' }),
  ]
  assert.deepEqual(upcomingClubBookings(rows, now).map((r) => r.booking_id), ['pronto', 'tarde'])
})
