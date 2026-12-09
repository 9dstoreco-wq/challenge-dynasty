// Que rechazos "permanentes" de apply_payment_result deben avisar a Luis por Telegram.
// El webhook responde 200 a todos ellos (para que Wompi deje de reintentar algo que nunca va a
// funcionar), pero algunos significan DINERO COBRADO QUE NO SE APLICO: monto/moneda/identidad
// distintos o una reserva que ya no existe. Antes solo quedaban en console.error (auditoria
// 2026-12-09). Sin APIs de Deno para poder probarlo desde Node: tests/wompi-webhook-alerts.test.mjs.

const ALERT_PATTERNS = [/mismatch/i, /BOOKING_NOT_FOUND/]

export function permanentRejectionNeedsAlert(message: string): boolean {
  return ALERT_PATTERNS.some((re) => re.test(message))
}
