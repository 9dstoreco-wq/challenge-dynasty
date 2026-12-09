'use client'
import { useState, type FormEvent } from 'react'
import { useRouter } from 'next/navigation'
import { useTranslations } from 'next-intl'
import { createClient } from '@/lib/supabase/client'
import { toSafeMessage } from '@/lib/safe-error'
import { blackoutRange, rulesForBookables, scheduleIsUniform, validateWeek, weekFromRules, type AvailabilityRuleRow, type DayHours } from '@/lib/dynasty/club-schedule'

export type ScheduleCourt = { bookableId: string; name: string }
export type ScheduleRule = AvailabilityRuleRow & { id: string; bookable_id: string }
export type ScheduleBlackout = { id: string; bookable_id: string; starts_at: string; ends_at: string; reason: string | null }

// Horario de atencion y bloqueos del club. Antes no habia como configurarlos desde la app
// (auditoria 2026-12-09): toda cancha quedaba reservable las 24 horas. Escribe directo en
// booking_availability_rules / booking_blackouts con la RLS de dueno que ya existia.
export default function ClubScheduleEditor({ courts, rules, blackouts }: { courts: ScheduleCourt[]; rules: ScheduleRule[]; blackouts: ScheduleBlackout[] }) {
  const t = useTranslations('ClubSchedule')
  const router = useRouter()
  const firstCourtRules = rules.filter((r) => r.bookable_id === courts[0]?.bookableId)
  const [week, setWeek] = useState<DayHours[]>(() => weekFromRules(firstCourtRules))
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [saved, setSaved] = useState<string | null>(null)
  const [bkCourt, setBkCourt] = useState('all')
  const [bkDate, setBkDate] = useState('')
  const [bkFrom, setBkFrom] = useState('08:00')
  const [bkTo, setBkTo] = useState('12:00')
  const [bkReason, setBkReason] = useState('')

  const uniform = scheduleIsUniform(rules, courts.map((c) => c.bookableId))
  const courtName = new Map(courts.map((c) => [c.bookableId, c.name]))
  const setDay = (day: number, patch: Partial<DayHours>) => setWeek((w) => w.map((d) => (d.day === day ? { ...d, ...patch } : d)))

  async function saveHours() {
    setError(null); setSaved(null)
    const invalid = validateWeek(week)
    if (invalid) { setError(t(invalid)); return }
    setBusy(true)
    const supabase = createClient()
    // Primero se insertan las reglas nuevas y luego se borra TODO lo demas de esas canchas (no una
    // lista vieja tomada al cargar la pagina): si algo falla a mitad, la cancha nunca queda sin
    // horario, y reintentar no duplica reglas (revision de codigo 2026-12-09).
    const courtIds = courts.map((c) => c.bookableId)
    const { data: inserted, error: insErr } = await supabase.from('booking_availability_rules').insert(rulesForBookables(week, courtIds)).select('id')
    if (insErr) { setBusy(false); setError(toSafeMessage(insErr, 'clubSchedule.saveHours', t('errSave'))); return }
    const newIds = (inserted ?? []).map((r) => r.id as string)
    let cleanup = supabase.from('booking_availability_rules').delete().in('bookable_id', courtIds)
    if (newIds.length) cleanup = cleanup.not('id', 'in', `(${newIds.join(',')})`)
    const { error: delErr } = await cleanup
    if (delErr) { setBusy(false); setError(toSafeMessage(delErr, 'clubSchedule.cleanHours', t('errSave'))); return }
    setBusy(false); setSaved(t('savedHours'))
    router.refresh()
  }

  async function addBlackout(e: FormEvent) {
    e.preventDefault(); setError(null); setSaved(null)
    const range = blackoutRange(bkDate, bkFrom, bkTo)
    if (!range) { setError(t('errBlackoutRange')); return }
    const ids = bkCourt === 'all' ? courts.map((c) => c.bookableId) : [bkCourt]
    setBusy(true)
    const { error: insErr } = await createClient().from('booking_blackouts').insert(ids.map((bookable_id) => ({ bookable_id, ...range, reason: bkReason.trim() || null })))
    setBusy(false)
    if (insErr) { setError(toSafeMessage(insErr, 'clubSchedule.addBlackout', t('errSave'))); return }
    setBkReason(''); setSaved(t('savedBlackout'))
    router.refresh()
  }

  async function removeBlackout(id: string) {
    setBusy(true); setError(null)
    const { error: delErr } = await createClient().from('booking_blackouts').delete().eq('id', id)
    setBusy(false)
    if (delErr) { setError(toSafeMessage(delErr, 'clubSchedule.removeBlackout', t('errSave'))); return }
    router.refresh()
  }

  const fmt = (iso: string, opts: Intl.DateTimeFormatOptions) => new Date(iso).toLocaleString('es-CO', { ...opts, timeZone: 'America/Bogota' })
  const input = 'bg-[#0A0A0C] border border-white/10 rounded-xl p-2 text-sm'

  return (
    <section className="rounded-2xl border border-white/10 bg-[#141416] p-6">
      <div className="text-xs tracking-[.3em] text-[#6FA3D8] font-black">{t('tag')}</div>
      <h2 className="text-2xl font-black mt-1">{t('title')}</h2>
      <p className="text-white/45 text-sm mt-1">{t('subtitle')}</p>

      {courts.length === 0 ? (
        <div className="mt-4 rounded-2xl border border-dashed border-white/10 p-6 text-white/45 text-sm">{t('noCourts')}</div>
      ) : (
        <>
          <h3 className="text-xs tracking-widest text-white/40 font-black uppercase mt-6">{t('hoursTitle')}</h3>
          <div className="mt-3 space-y-2">
            {week.map((d) => (
              <div key={d.day} className="flex flex-wrap items-center gap-3">
                <label className="w-32 flex items-center gap-2 text-sm font-bold">
                  <input type="checkbox" checked={d.open} onChange={(e) => setDay(d.day, { open: e.target.checked })} />
                  {t(`day${d.day}`)}
                </label>
                {d.open ? (
                  <>
                    <input type="time" aria-label={t('opensAt', { day: t(`day${d.day}`) })} value={d.start} onChange={(e) => setDay(d.day, { start: e.target.value })} className={input} />
                    <span className="text-white/40 text-sm">–</span>
                    <input type="time" aria-label={t('closesAt', { day: t(`day${d.day}`) })} value={d.end} onChange={(e) => setDay(d.day, { end: e.target.value })} className={input} />
                  </>
                ) : (
                  <span className="text-white/40 text-sm">{t('closed')}</span>
                )}
              </div>
            ))}
          </div>
          <p className="text-xs text-white/40 mt-2">{t('hoursHint')}</p>
          {!uniform && <p role="note" className="text-xs text-amber-200 mt-2">{t('nonUniformWarning')}</p>}
          <button type="button" disabled={busy} onClick={saveHours} className="mt-3 rounded-xl bg-[#D4AF37] text-black font-black px-5 py-2 text-sm disabled:opacity-50">{t('saveHours')}</button>

          <h3 className="text-xs tracking-widest text-white/40 font-black uppercase mt-8">{t('blackoutsTitle')}</h3>
          <form onSubmit={addBlackout} className="mt-3 grid sm:grid-cols-2 lg:grid-cols-5 gap-2">
            <select aria-label={t('court')} value={bkCourt} onChange={(e) => setBkCourt(e.target.value)} className={input}>
              <option value="all">{t('allCourts')}</option>
              {courts.map((c) => <option key={c.bookableId} value={c.bookableId}>{c.name}</option>)}
            </select>
            <input type="date" required aria-label={t('date')} value={bkDate} onChange={(e) => setBkDate(e.target.value)} className={input} />
            <div className="flex items-center gap-1">
              <input type="time" required aria-label={t('from')} value={bkFrom} onChange={(e) => setBkFrom(e.target.value)} className={input} />
              <span className="text-white/40">–</span>
              <input type="time" required aria-label={t('to')} value={bkTo} onChange={(e) => setBkTo(e.target.value)} className={input} />
            </div>
            <input type="text" maxLength={120} placeholder={t('reasonPlaceholder')} aria-label={t('reason')} value={bkReason} onChange={(e) => setBkReason(e.target.value)} className={input} />
            <button type="submit" disabled={busy} className="rounded-xl border border-[#D4AF37]/40 text-[#D4AF37] font-black px-4 py-2 text-sm disabled:opacity-50">{t('addBlackout')}</button>
          </form>
          {blackouts.length === 0 ? (
            <p className="text-white/40 text-sm mt-3">{t('noBlackouts')}</p>
          ) : (
            <ul className="mt-3 divide-y divide-white/5">
              {blackouts.map((b) => (
                <li key={b.id} className="py-2 flex items-center justify-between gap-3 text-sm">
                  <span>
                    <strong>{fmt(b.starts_at, { weekday: 'short', day: 'numeric', month: 'short' })}</strong>{' '}
                    {fmt(b.starts_at, { hour: '2-digit', minute: '2-digit' })} – {fmt(b.ends_at, { hour: '2-digit', minute: '2-digit' })} · {courtName.get(b.bookable_id) ?? '—'}
                    {b.reason ? ` · ${b.reason}` : ''}
                  </span>
                  <button type="button" disabled={busy} onClick={() => removeBlackout(b.id)} className="text-xs font-black text-red-200">{t('remove')}</button>
                </li>
              ))}
            </ul>
          )}
        </>
      )}
      {error && <div role="alert" className="mt-4 rounded-xl border border-red-400/20 bg-red-400/10 p-3 text-sm">{error}</div>}
      {saved && <div role="status" className="mt-4 rounded-xl border border-emerald-400/20 bg-emerald-400/10 p-3 text-sm">{saved}</div>}
    </section>
  )
}
