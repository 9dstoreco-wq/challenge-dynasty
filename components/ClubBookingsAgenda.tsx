'use client'
import { useState } from 'react'
import { useRouter } from 'next/navigation'
import { useTranslations } from 'next-intl'
import { createClient } from '@/lib/supabase/client'
import { toSafeMessage } from '@/lib/safe-error'
import type { ClubBookingRow, PendingRefund } from '@/lib/dynasty/club-income'

// Agenda del club: reservas que recibieron sus canchas y clases (RPC get_club_bookings).
// Antes el club no veia quien reservaba ni podia hacer nada (auditoria 2026-12-09). Desde aqui
// registra un pago en efectivo (club_record_cash_payment) o cancela (club_cancel_booking).
// La confirmacion es en dos pasos dentro de la fila, sin window.confirm.
export default function ClubBookingsAgenda({ rows, refunds = [] }: { rows: ClubBookingRow[]; refunds?: PendingRefund[] }) {
  const t = useTranslations('ClubAgenda')
  const router = useRouter()
  const [busy, setBusy] = useState<string | null>(null)
  const [confirming, setConfirming] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)

  // rows ya viene filtrado y ordenado por la pagina (servidor): proximas, pendientes o confirmadas.
  const upcoming = rows

  async function recordCash(id: string) {
    setBusy(id); setError(null)
    const { error: rpcError } = await createClient().rpc('club_record_cash_payment', { p_booking_id: id })
    setBusy(null)
    if (rpcError) { setError(toSafeMessage(rpcError, 'clubAgenda.cash', t('errCash'))); return }
    router.refresh()
  }

  async function cancel(id: string) {
    setBusy(id); setError(null)
    const { error: rpcError } = await createClient().rpc('club_cancel_booking', { p_booking_id: id, p_reason: null })
    setBusy(null); setConfirming(null)
    if (rpcError) { setError(toSafeMessage(rpcError, 'clubAgenda.cancel', t('errCancel'))); return }
    router.refresh()
  }

  const fmtDate = (iso: string) =>
    new Date(iso).toLocaleString('es-CO', { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', timeZone: 'America/Bogota' })
  const fmtTime = (iso: string) =>
    new Date(iso).toLocaleTimeString('es-CO', { hour: '2-digit', minute: '2-digit', timeZone: 'America/Bogota' })

  return (
    <section className="rounded-2xl border border-white/10 bg-[#141416] p-6">
      <div className="text-xs tracking-[.3em] text-[#6FA3D8] font-black">{t('tag')}</div>
      <h2 className="text-2xl font-black mt-1">{t('title')}</h2>
      <p className="text-white/45 text-sm mt-1">{t('subtitle')}</p>
      {refunds.length > 0 && (
        <div className="mt-4 rounded-2xl border border-amber-400/30 bg-amber-400/10 p-4">
          <div className="font-black text-sm">{t('refundsTitle')}</div>
          <p className="text-xs text-white/60 mt-1">{t('refundsHint')}</p>
          <ul className="mt-2 space-y-1 text-sm">
            {refunds.map((r) => (
              <li key={r.booking_id} className="flex flex-wrap justify-between gap-2">
                <span>{r.player_name} · {r.bookable_title} · {fmtDate(r.starts_at)} · {r.reason === 'overpaid' ? t('refundOverpaid') : t('refundCancelled')}</span>
                <strong>{r.refund.toLocaleString('es-CO')} {r.currency_code}</strong>
              </li>
            ))}
          </ul>
        </div>
      )}
      {error && <div role="alert" className="mt-4 rounded-xl border border-red-400/20 bg-red-400/10 p-3 text-sm">{error}</div>}
      {upcoming.length === 0 ? (
        <div className="mt-4 rounded-2xl border border-dashed border-white/10 p-6 text-white/45 text-sm">{t('empty')}</div>
      ) : (
        <ul className="mt-4 divide-y divide-white/5">
          {upcoming.map((r) => {
            const paid = r.payment_status === 'paid' || Number(r.amount_paid) >= Number(r.amount)
            return (
              <li key={r.booking_id} className="py-3 flex flex-wrap items-center justify-between gap-3">
                <div className="min-w-0">
                  <div className="font-black">{fmtDate(r.starts_at)} – {r.ends_at ? fmtTime(r.ends_at) : ""} · {r.bookable_title}</div>
                  <div className="text-xs text-white/50 mt-0.5">
                    {r.player_name}{r.player_username ? ` (@${r.player_username})` : ''} · {Number(r.amount).toLocaleString('es-CO')} {r.currency_code} ·{' '}
                    <span className={paid ? 'text-emerald-300' : 'text-[#D4AF37]'}>{paid ? t('paid') : t('unpaid')}</span>
                  </div>
                </div>
                <div className="flex gap-2">
                  {!paid && Number(r.amount) > 0 && (
                    <button type="button" disabled={busy === r.booking_id} onClick={() => recordCash(r.booking_id)}
                      className="rounded-xl border border-emerald-400/30 px-3 py-2 text-xs font-black hover:bg-emerald-400/10 disabled:opacity-50">
                      {t('markCash')}
                    </button>
                  )}
                  {confirming === r.booking_id ? (
                    <>
                      <button type="button" disabled={busy === r.booking_id} onClick={() => cancel(r.booking_id)}
                        className="rounded-xl bg-red-500/80 px-3 py-2 text-xs font-black disabled:opacity-50">
                        {paid ? t('confirmCancelPaid') : t('confirmCancel')}
                      </button>
                      <button type="button" onClick={() => setConfirming(null)} className="rounded-xl border border-white/10 px-3 py-2 text-xs font-black">
                        {t('keep')}
                      </button>
                    </>
                  ) : (
                    <button type="button" onClick={() => setConfirming(r.booking_id)}
                      className="rounded-xl border border-white/10 px-3 py-2 text-xs font-black hover:bg-white/5">
                      {t('cancel')}
                    </button>
                  )}
                </div>
              </li>
            )
          })}
        </ul>
      )}
    </section>
  )
}
