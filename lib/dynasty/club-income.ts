// Resumen de ingresos del club a partir de las filas de la RPC get_club_bookings
// (supabase/migrations/20261209120000_add_get_club_bookings_rpc.sql). "Cobrado" sale de los
// pagos reales (payment_records: Wompi o efectivo registrado por el club), no del monto de la
// reserva. Funcion pura para poder probarla sin base de datos (tests/club-income.test.mjs).

export type ClubBookingRow = {
  booking_id: string
  bookable_id?: string
  bookable_title: string
  starts_at: string
  ends_at?: string
  status: string
  payment_status: string
  amount: number | string
  currency_code: string
  amount_paid: number | string
  paid_at: string | null
  payment_provider: string | null
  player_name: string
  player_username?: string | null
  created_at?: string
}

export type ClubIncomeSummary = {
  collected: number
  thisMonth: number
  pending: number
  paidBookings: number
  currency: string
  recent: ClubBookingRow[]
}

const OPEN_STATUSES = new Set(['pending', 'confirmed', 'completed'])

export function summarizeClubIncome(rows: ClubBookingRow[], now: Date = new Date()): ClubIncomeSummary {
  // Inicio del mes en hora de Colombia (UTC-5, sin horario de verano). Con la hora del servidor
  // (UTC en Vercel) los pagos de 7pm a medianoche del ultimo dia del mes caian en el mes siguiente.
  const bogotaNow = new Date(now.getTime() - 5 * 60 * 60 * 1000)
  const monthStart = new Date(Date.UTC(bogotaNow.getUTCFullYear(), bogotaNow.getUTCMonth(), 1, 5))
  let collected = 0
  let thisMonth = 0
  let pending = 0
  let paidBookings = 0

  for (const r of rows) {
    const paid = Number(r.amount_paid || 0)
    collected += paid
    if (paid > 0 && r.paid_at && new Date(r.paid_at) >= monthStart) thisMonth += paid
    if (paid > 0) paidBookings += 1
    if (OPEN_STATUSES.has(r.status)) pending += Math.max(0, Number(r.amount || 0) - paid)
  }

  const recent = rows
    .filter((r) => Number(r.amount_paid || 0) > 0)
    .sort((a, b) => new Date(b.paid_at ?? 0).getTime() - new Date(a.paid_at ?? 0).getTime())
    .slice(0, 8)

  return { collected, thisMonth, pending, paidBookings, currency: rows[0]?.currency_code ?? 'COP', recent }
}

// Agenda del club: reservas vigentes (pendientes o confirmadas) que aun no terminaron hace mas de
// 2 horas, de la mas proxima a la mas lejana. Pura para poder probarla (tests/club-income.test.mjs).
export function upcomingClubBookings(rows: ClubBookingRow[], now: Date = new Date()): ClubBookingRow[] {
  const cutoff = now.getTime() - 2 * 60 * 60 * 1000
  return rows
    .filter((r) => (r.status === 'pending' || r.status === 'confirmed') && new Date(r.ends_at ?? r.starts_at).getTime() >= cutoff)
    .sort((a, b) => new Date(a.starts_at).getTime() - new Date(b.starts_at).getTime())
}

export type PendingRefund = {
  booking_id: string
  player_name: string
  bookable_title: string
  starts_at: string
  refund: number
  currency_code: string
  reason: 'cancelled' | 'overpaid'
}

// Dinero que el club debe devolver: reservas canceladas o vencidas que tienen cobro (el club o el
// jugador cancelo una reserva pagada, o llego un pago tarde) y reservas cobradas por encima de su
// precio (p.ej. efectivo + un pago de Wompi que ya estaba en curso). Cuando el club reembolsa por
// Wompi, refunded_amount baja amount_paid y la fila sale sola de esta lista.
export function pendingRefunds(rows: ClubBookingRow[]): PendingRefund[] {
  const out: PendingRefund[] = []
  for (const r of rows) {
    const paid = Number(r.amount_paid) || 0
    const amount = Number(r.amount) || 0
    const base = { booking_id: r.booking_id, player_name: r.player_name, bookable_title: r.bookable_title, starts_at: r.starts_at, currency_code: r.currency_code }
    if ((r.status === 'cancelled' || r.status === 'expired') && paid > 0) out.push({ ...base, refund: paid, reason: 'cancelled' })
    else if (paid > amount && amount > 0) out.push({ ...base, refund: paid - amount, reason: 'overpaid' })
  }
  return out
}
