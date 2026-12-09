// Horario de atencion semanal del club y bloqueos de fechas, para ClubScheduleEditor.
// Escribe en booking_availability_rules / booking_blackouts (tablas y RLS de dueno ya existen,
// migracion 20261128043500; los triggers check_booking_availability_hours y
// check_booking_blackout rechazan reservas fuera de horario o en un bloqueo).
// Puro para probarlo sin base de datos: tests/club-schedule.test.mjs.

export type DayHours = { day: number; open: boolean; start: string; end: string }

export type AvailabilityRuleRow = {
  day_of_week: number
  start_time: string | null
  end_time: string | null
  is_available: boolean
}

// Colombia no tiene horario de verano: siempre UTC-5.
export const CLUB_TIMEZONE = 'America/Bogota'
const BOGOTA_OFFSET = '-05:00'

// Lunes primero, domingo al final (day_of_week de Postgres: 0 = domingo).
export const WEEK_ORDER = [1, 2, 3, 4, 5, 6, 0] as const

export const DEFAULT_WEEK: DayHours[] = WEEK_ORDER.map((day) => ({ day, open: true, start: '06:00', end: '22:00' }))

const hhmm = (t: string | null | undefined, fallback: string) => (t ? t.slice(0, 5) : fallback)

export function weekFromRules(rules: AvailabilityRuleRow[]): DayHours[] {
  const available = rules.filter((r) => r.is_available)
  if (available.length === 0) return DEFAULT_WEEK.map((d) => ({ ...d }))
  return WEEK_ORDER.map((day) => {
    const rule = available.find((r) => r.day_of_week === day)
    return rule
      ? { day, open: true, start: hhmm(rule.start_time, '06:00'), end: hhmm(rule.end_time, '22:00') }
      : { day, open: false, start: '06:00', end: '22:00' }
  })
}

export function validateWeek(week: DayHours[]): 'errNoOpenDay' | 'errHours' | null {
  const open = week.filter((d) => d.open)
  if (open.length === 0) return 'errNoOpenDay'
  if (open.some((d) => !d.start || !d.end || d.end <= d.start)) return 'errHours'
  return null
}

export function rulesForBookables(week: DayHours[], bookableIds: string[]) {
  return bookableIds.flatMap((bookable_id) =>
    week
      .filter((d) => d.open)
      .map((d) => ({
        bookable_id,
        day_of_week: d.day,
        start_time: d.start,
        end_time: d.end,
        timezone: CLUB_TIMEZONE,
        is_available: true,
      })),
  )
}

export function blackoutRange(date: string, from: string, to: string): { starts_at: string; ends_at: string } | null {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || !/^\d{2}:\d{2}$/.test(from) || !/^\d{2}:\d{2}$/.test(to)) return null
  if (to <= from) return null
  const starts = new Date(`${date}T${from}:00${BOGOTA_OFFSET}`)
  const ends = new Date(`${date}T${to}:00${BOGOTA_OFFSET}`)
  if (Number.isNaN(starts.getTime()) || Number.isNaN(ends.getTime())) return null
  return { starts_at: starts.toISOString(), ends_at: ends.toISOString() }
}
