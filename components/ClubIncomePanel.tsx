import { getTranslations } from 'next-intl/server'
import { createClient } from '@/lib/supabase/server'
import { ArrowDownLeft, CalendarCheck, Clock3, TrendingUp } from 'lucide-react'
import type { ReactNode } from 'react'
import { summarizeClubIncome, type ClubBookingRow } from '@/lib/dynasty/club-income'

// Ingresos del club. Antes leia booking_payment_records, una tabla que ningun flujo llena: con
// reservas pagadas por Wompi el club veia "0 COP" (auditoria funcional 2026-12-09). Ahora sale
// de la RPC get_club_bookings, que cruza las reservas de las canchas/clases del club con los
// pagos reales (payment_records) y solo responde al dueno del club (o a quien tenga permiso).
export default async function ClubIncomePanel({ organizationId }: { organizationId: string }) {
  const t = await getTranslations('ClubIncome')
  const supabase = await createClient()

  const { data, error } = await supabase.rpc('get_club_bookings', { p_organization_id: organizationId })
  const rows: ClubBookingRow[] = error ? [] : ((data ?? []) as ClubBookingRow[])
  const s = summarizeClubIncome(rows)
  const fmt = (n: number) => `${n.toLocaleString('es-CO')} ${s.currency}`

  return (
    <section className="rounded-2xl border border-white/10 bg-[#141416] p-6">
      <div className="text-xs tracking-[.3em] text-[#6FA3D8] font-black">{t('tag')}</div>
      <h2 className="text-2xl font-black mt-1">{t('title')}</h2>
      <p className="text-white/45 text-sm mt-1">{t('subtitle')}</p>

      <div className="grid sm:grid-cols-2 lg:grid-cols-4 gap-4 mt-5">
        <Metric icon={<ArrowDownLeft size={20} />} label={t('collected')} value={fmt(s.collected)} />
        <Metric icon={<TrendingUp size={20} />} label={t('thisMonth')} value={fmt(s.thisMonth)} />
        <Metric icon={<Clock3 size={20} />} label={t('pending')} value={fmt(s.pending)} />
        <Metric icon={<CalendarCheck size={20} />} label={t('paidBookings')} value={String(s.paidBookings)} />
      </div>

      <h3 className="text-xs tracking-widest text-white/40 font-black uppercase mt-7">{t('recentTitle')}</h3>
      {error ? (
        <div className="mt-3 rounded-2xl border border-red-400/20 bg-red-400/10 p-6 text-sm">{t('loadError')}</div>
      ) : s.recent.length === 0 ? (
        <div className="mt-3 rounded-2xl border border-dashed border-white/10 p-6 text-white/45 text-sm">{t('empty')}</div>
      ) : (
        <div className="mt-3 divide-y divide-white/5">
          {s.recent.map((r) => (
            <div key={r.booking_id} className="py-3 flex items-center justify-between gap-3">
              <div>
                <div className="font-black">{r.player_name} · {r.bookable_title}</div>
                <div className="text-xs text-white/40 mt-0.5">
                  {r.paid_at ? new Date(r.paid_at).toLocaleString('es-CO', { timeZone: 'America/Bogota' }) : '—'}
                  {' · '}
                  {r.payment_provider === 'cash' ? t('viaCash') : t('viaOnline')}
                </div>
              </div>
              <div className="font-black text-right">{Number(r.amount_paid).toLocaleString('es-CO')} {r.currency_code}</div>
            </div>
          ))}
        </div>
      )}
    </section>
  )
}

function Metric({ icon, label, value }: { icon: ReactNode; label: string; value: string }) {
  return (
    <div className="rounded-2xl border border-white/10 bg-black/20 p-4">
      <div className="text-[#6FA3D8]">{icon}</div>
      <div className="text-[11px] text-white/40 uppercase tracking-widest mt-3">{label}</div>
      <div className="text-xl font-black mt-1">{value}</div>
    </div>
  )
}
