// Pruebas de supabase/functions/wompi-webhook/alerts.ts.
// BUG ENCONTRADO EN AUDITORIA (2026-12-09): cuando apply_payment_result rechazaba un pago YA
// VERIFICADO por Wompi por monto/moneda/identidad distintos, el webhook respondia 200 (para que
// Wompi no reintente) y solo dejaba un console.error: dinero cobrado que no se aplica a ninguna
// reserva y nadie se entera. Esos casos deben avisar por Telegram; los rechazos benignos
// (evento repetido, estado que no puede retroceder) no.
// Se corren con: npm test
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { permanentRejectionNeedsAlert } from '../supabase/functions/wompi-webhook/alerts.ts'

test('monto, moneda o identidad distintos -> alerta', () => {
  for (const msg of [
    'PAYMENT_AMOUNT_OR_CURRENCY_MISMATCH',
    'PAYMENT_IDENTITY_MISMATCH',
    'payment_identity_mismatch',
    'payment_event_identity_mismatch',
    'amount_mismatch',
    'currency_mismatch',
    'PAYMENT_EVENT_ID_MISMATCH',
  ]) assert.equal(permanentRejectionNeedsAlert(msg), true, msg)
})

test('rechazos benignos (reintentos, estados finales) -> sin alerta', () => {
  for (const msg of [
    'PAYMENT_STATE_REGRESSION',
    'PAYMENT_TERMINAL_STATE',
    'PAYMENT_EVENT_ALREADY_USED',
    'payment_event_already_used',
    'order_not_payable',
  ]) assert.equal(permanentRejectionNeedsAlert(msg), false, msg)
})

test('BOOKING_NOT_FOUND con un pago verificado tambien se avisa (dinero sin reserva)', () => {
  assert.equal(permanentRejectionNeedsAlert('BOOKING_NOT_FOUND'), true)
})
