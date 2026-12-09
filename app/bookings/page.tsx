import Sidebar from '@/components/Sidebar'
import BottomNav from '@/components/BottomNav'
import BookingControlCenter from '@/components/BookingControlCenter'
import { createClient } from '@/lib/supabase/server'
import PageHero from '@/components/PageHero'
import { getTranslations } from 'next-intl/server'
export const dynamic='force-dynamic'
export default async function BookingsPage({searchParams}:{searchParams:Promise<{booking?:string}>}){
 const supabase=await createClient(); const t=await getTranslations('Bookings'); const {data:userData}=await supabase.auth.getUser(); const user=userData.user
 const {booking:returnedBookingId}=await searchParams
 const [{data:bookables=[]},{data:bookings=[]}]=await Promise.all([
   supabase.from('bookable_entities').select('id,title,activity_name,duration_minutes,price,currency_code,capacity,booking_mode,location_id').eq('status','active').order('title').limit(80),
   user?supabase.from('bookings').select('id,bookable_id,starts_at,ends_at,status,payment_status,amount,currency_code,quantity').eq('booked_by',user.id).order('starts_at',{ascending:false}).limit(30):Promise.resolve({data:[]}),
 ])
 // Regreso desde Wompi (redirectUrl = /bookings?booking=<id>): el webhook puede tardar unos
 // segundos en confirmar, asi que se avisa el estado real de esa reserva en vez de dejar al
 // jugador adivinando.
 // Nombre del club de cada cancha: sin esto el selector mezclaba canchas de clubes distintos sin decir de cual era cada una.
 // get_bookable_club_names (migracion 20261209160000) solo expone el nombre publico del club; organization_resources sigue siendo solo del dueno.
 const {data:clubNameRows}=(bookables??[]).length?await supabase.rpc('get_bookable_club_names',{p_bookable_ids:(bookables??[]).map(b=>b.id)}):{data:[]}
 const clubNameById=new Map(((clubNameRows??[]) as {bookable_id:string;club_name:string}[]).map(r=>[r.bookable_id,r.club_name]))
 const bookableRows=(bookables??[]).map(b=>({...b,club_name:clubNameById.get(b.id)??null}))
 const returned=returnedBookingId?(bookings??[]).find(b=>b.id===returnedBookingId):undefined
 return <main className="min-h-screen arena-bg text-white "><Sidebar/><section className="lg:pl-64 p-6 lg:p-12 max-w-[1400px] mx-auto"><div className="mb-8"><PageHero><div className="text-[#D4AF37] text-xs font-black tracking-[.28em] uppercase">Dynasty Booking OS</div><h1 className="text-4xl md:text-6xl font-display font-black tracking-wide tracking-tight mt-2">{t('title')}</h1><p className="text-white/50 mt-3 max-w-3xl">{t('subtitle')}</p></PageHero></div>{returned&&<div role="status" className={`mb-6 rounded-2xl border p-4 text-sm ${returned.payment_status==='paid'?'border-emerald-400/30 bg-emerald-400/10':'border-[#D4AF37]/30 bg-[#D4AF37]/10'}`}>{returned.payment_status==='paid'?t('paymentReturnPaid'):t('paymentReturnPending')}</div>}<BookingControlCenter bookables={bookableRows} bookings={bookings ?? []}/></section><BottomNav /></main>
}
