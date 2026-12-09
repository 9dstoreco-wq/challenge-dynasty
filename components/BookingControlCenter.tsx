'use client'

import { useMemo, useState } from 'react'
import { useRouter } from 'next/navigation'
import { createClient } from '@/lib/supabase/client'
import { CalendarDays, Clock3, CreditCard, Loader2, ShieldCheck, XCircle } from 'lucide-react'
import { toSafeMessage } from '@/lib/safe-error'
import { WompiCheckoutButton } from '@/components/WompiCheckoutButton'
import { useTranslations } from 'next-intl'

type Bookable={id:string;title:string;activity_name:string|null;duration_minutes:number;price:number;currency_code:string;capacity:number;booking_mode:string;location_id:string|null;club_name?:string|null}
type Booking={id:string;bookable_id:string;starts_at:string;ends_at:string;status:string;payment_status:string;amount:number;currency_code:string;quantity:number}

export default function BookingControlCenter({bookables,bookings}:{bookables:Bookable[];bookings:Booking[]}){
 const t=useTranslations('Bookings')
 const BOOKING_STATUS_LABELS:Record<string,string>={pending:t('status.pending'),confirmed:t('status.confirmed'),waitlisted:t('status.waitlisted'),cancelled:t('status.cancelled'),completed:t('status.completed'),no_show:t('status.no_show'),expired:t('status.expired')}
 const BOOKING_PAYMENT_STATUS_LABELS:Record<string,string>={not_required:t('paymentStatus.not_required'),pending:t('paymentStatus.pending'),paid:t('paymentStatus.paid'),refunded:t('paymentStatus.refunded'),partially_refunded:t('paymentStatus.partially_refunded'),failed:t('paymentStatus.failed')}
 const supabase=createClient()
 const router=useRouter()
 const [confirmCancel,setConfirmCancel]=useState<string|null>(null)
 const titleById=useMemo(()=>new Map(bookables.map(x=>[x.id,x.club_name?`${x.title} · ${x.club_name}`:x.title])),[bookables])
 const [bookableId,setBookableId]=useState(bookables[0]?.id||'')
 // Mismo ajuste que en NewChallengeForm: toISOString() siempre da UTC, asi que sin restar el
 // offset del huso horario el campo de fecha/hora salia precargado con la hora de Londres, no la
 // de Colombia (ej. mostraba "14:32" cuando la hora local real era "09:32").
 const [starts,setStarts]=useState(()=>{const d=new Date(Date.now()+60*60*1000); return new Date(d.getTime()-d.getTimezoneOffset()*60*1000).toISOString().slice(0,16)})
 const [quantity,setQuantity]=useState(1)
 const [busy,setBusy]=useState(false)
 const [message,setMessage]=useState<string|null>(null)
 const [error,setError]=useState<string|null>(null)
 const selected=useMemo(()=>bookables.find(x=>x.id===bookableId),[bookables,bookableId])
 const end=useMemo(()=> selected ? new Date(new Date(starts).getTime()+selected.duration_minutes*60000).toISOString() : '',[starts,selected])
 async function reserve(){
  if(!selected) return
  setBusy(true); setError(null); setMessage(null)
  try{
   const {data:userData}=await supabase.auth.getUser(); if(!userData.user) throw new Error(t('loginRequired'))
   const {data,error:rpcError}=await supabase.rpc('create_atomic_booking',{p_requested_by:userData.user.id,p_starts_at:new Date(starts).toISOString(),p_ends_at:end,p_items:[{bookable_id:selected.id,quantity}]})
   if(rpcError) throw rpcError
   setMessage(t('bookingCreated',{id:String(data).slice(0,8)}))
   // Sin esto la reserva nueva no aparecia en 'Mis reservas' (ni su boton de pago) hasta recargar.
   router.refresh()
  }catch(e){setError(toSafeMessage(e,'bookings.reserve',t('bookingFailed')))}finally{setBusy(false)}
 }
 // BUG ENCONTRADO EN AUDITORIA (2026-11-23): cancelar una reserva YA PAGADA no pedia ninguna
 // confirmacion -- un toque sin querer la cancelaba de una. El flujo gemelo de cancelar inscripcion
 // a torneo (TournamentStatusPanel) si confirma; se copia el mismo candado aqui.
 // (2026-12-09) La confirmacion ahora es en dos pasos dentro de la tarjeta, y se refresca la lista.
 async function cancel(id:string){setBusy(true);setError(null);setMessage(null);try{const {error:e}=await supabase.rpc('cancel_booking',{p_booking_id:id});if(e)throw e;setMessage(t('bookingCancelled'));router.refresh()}catch(e){setError(toSafeMessage(e,'bookings.cancel',t('cancelFailed')))}finally{setBusy(false);setConfirmCancel(null)}}
 return <div className="space-y-6">
  <section className="card-fut-plain border border-white/10 bg-[#141416] p-6">
   <div className="flex items-start justify-between gap-4"><div><div className="text-xs tracking-[.25em] text-[#D4AF37] font-black">BOOKING ENGINE</div><h2 className="text-2xl font-black mt-1">{t('engineTitle')}</h2><p className="text-sm text-white/45 mt-2 max-w-2xl">{t('engineBody')}</p></div><ShieldCheck className="text-[#D4AF37]"/></div>
   {bookables.length===0 ? <div className="mt-6 rounded-2xl border border-dashed border-white/10 p-8 text-white/45">{t('noBookables')}</div> : <>
    <div className="grid md:grid-cols-[1.4fr_.8fr_.5fr] gap-3 mt-6">
      <select value={bookableId} onChange={e=>setBookableId(e.target.value)} className="bg-[#0A0A0C] border border-white/10 rounded-xl p-3 text-sm">{bookables.map(x=><option key={x.id} value={x.id}>{x.title}{x.club_name?` · ${x.club_name}`:''} · {x.activity_name||t('defaultService')} · {Number(x.price).toLocaleString('es-CO')} {x.currency_code}</option>)}</select>
      <input type="datetime-local" value={starts} onChange={e=>setStarts(e.target.value)} className="bg-[#0A0A0C] border border-white/10 rounded-xl p-3 text-sm" aria-label={t('startLabel')}/>
      <input type="number" min="1" max={selected?.capacity||1} value={quantity} onChange={e=>setQuantity(Math.max(1,Math.min(selected?.capacity||1,Number(e.target.value)||1)))} className="bg-[#0A0A0C] border border-white/10 rounded-xl p-3 text-sm" aria-label={t('quantityLabel')}/>
    </div>
    {selected&&<div className="grid md:grid-cols-4 gap-3 mt-4 text-sm"><div className="rounded-xl bg-black/15 p-3"><Clock3 size={15} className="text-[#D4AF37]"/><div className="text-white/40 mt-1">{t('duration')}</div><strong>{selected.duration_minutes} min</strong></div><div className="rounded-xl bg-black/15 p-3"><CalendarDays size={15} className="text-[#D4AF37]"/><div className="text-white/40 mt-1">{t('capacity')}</div><strong>{selected.capacity}</strong></div><div className="rounded-xl bg-black/15 p-3"><CreditCard size={15} className="text-[#D4AF37]"/><div className="text-white/40 mt-1">{t('total')}</div><strong>{(Number(selected.price)*quantity).toLocaleString('es-CO')} {selected.currency_code}</strong></div><div className="rounded-xl bg-black/15 p-3"><div className="text-white/40">{t('ends')}</div><strong>{new Date(end).toLocaleString('es-CO')}</strong></div></div>}
    <button disabled={busy||!selected} onClick={reserve} className="mt-5 w-full md:w-auto rounded-xl bg-[#D4AF37] text-black font-black px-6 py-3 inline-flex items-center justify-center gap-2">{busy?<Loader2 size={16} className="animate-spin"/>:<CalendarDays size={16}/>} {busy?t('processing'):t('confirmBooking')}</button>
   </>}
   {(message||error)&&<div className={`mt-4 rounded-2xl border p-4 text-sm ${error?'border-red-400/20 bg-red-400/10':'border-emerald-400/20 bg-emerald-400/10'}`}>{error||message}</div>}
  </section>
  <section className="card-fut-plain border border-white/10 bg-[#141416] p-6"><div className="flex items-center justify-between"><div><div className="text-xs tracking-[.2em] text-[#D4AF37] font-black">MY BOOKINGS</div><h2 className="text-2xl font-black mt-1">{t('scheduleTitle')}</h2></div><span className="text-xs text-white/40">{t('bookingsCount',{count:bookings.length})}</span></div>{bookings.length===0?<div className="mt-5 rounded-2xl border border-dashed border-white/10 p-8 text-white/45">{t('noBookings')}</div>:<div className="mt-5 space-y-3">{bookings.map(b=><article key={b.id} className="rounded-2xl border border-white/10 bg-black/10 p-4"><div className="flex flex-wrap items-start justify-between gap-4"><div><div className="text-xs text-[#D4AF37] uppercase tracking-widest font-black">{BOOKING_STATUS_LABELS[b.status]||b.status}</div><div className="font-black mt-1">{titleById.get(b.bookable_id)??t('defaultService')}</div><div className="text-sm text-white/70">{new Date(b.starts_at).toLocaleString('es-CO',{timeZone:'America/Bogota'})}</div><div className="text-xs text-white/40 mt-1">{t('paymentLabel')}: {BOOKING_PAYMENT_STATUS_LABELS[b.payment_status]||b.payment_status} · {t('quantityLabel')}: {b.quantity}</div></div><div className="text-right"><div className="font-black">{Number(b.amount).toLocaleString('es-CO')} {b.currency_code}</div>{(b.payment_status==='pending'||b.payment_status==='failed')&&(b.status==='pending'||b.status==='confirmed')&&<div className="mt-2"><WompiCheckoutButton domain="booking" rowId={b.id} className="rounded-lg bg-[#00A99D] px-4 py-2 text-xs font-black text-white inline-flex items-center justify-center gap-1"/></div>}{(b.status==='pending'||b.status==='confirmed')&&(confirmCancel===b.id?<div className="mt-2 flex flex-col items-end gap-1"><span className="text-xs text-white/60 max-w-[16rem]">{t('cancelBookingConfirm')}</span><div className="flex gap-2"><button disabled={busy} onClick={()=>cancel(b.id)} className="rounded-lg bg-red-500/80 px-3 py-1 text-xs font-black">{t('cancelYes')}</button><button onClick={()=>setConfirmCancel(null)} className="rounded-lg border border-white/10 px-3 py-1 text-xs font-black">{t('cancelNo')}</button></div></div>:<button disabled={busy} onClick={()=>setConfirmCancel(b.id)} className="mt-2 text-xs font-black text-red-200 inline-flex items-center gap-1"><XCircle size={14}/> {t('cancel')}</button>)}</div></div></article>)}</div>}</section>
 </div>
}
