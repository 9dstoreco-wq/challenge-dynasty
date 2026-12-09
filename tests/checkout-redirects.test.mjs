// Cada redirectPath que lib/dynasty/checkout-resolvers.ts entrega a Wompi debe existir como
// pagina en app/. BUG ENCONTRADO EN AUDITORIA FUNCIONAL (2026-12-09): las reservas redirigian a
// /bookings/<id>, ruta que no existe -> el jugador terminaba de pagar y caia en un 404.
// Se corren con: npm test
import { test } from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const source = fs.readFileSync(path.join(root, 'lib/dynasty/checkout-resolvers.ts'), 'utf8')

function pageExists(routePath) {
  const clean = routePath.split('?')[0].replace(/\/$/, '')
  const segments = clean.split('/').filter(Boolean)
  let dir = path.join(root, 'app')
  for (const seg of segments) {
    const literal = path.join(dir, seg)
    if (seg !== '[id]' && fs.existsSync(literal)) { dir = literal; continue }
    const dynamic = fs.existsSync(dir) ? fs.readdirSync(dir).find((d) => /^\[.+\]$/.test(d)) : null
    if (!dynamic) return false
    dir = path.join(dir, dynamic)
  }
  return fs.existsSync(path.join(dir, 'page.tsx'))
}

test('todas las redirecciones post-pago apuntan a paginas que existen', () => {
  const templates = [...source.matchAll(/redirectPath:\s*`([^`]+)`/g)].map((m) => m[1])
  assert.ok(templates.length >= 3, 'se esperaban redirectPath de booking, tournament y marketplace')
  for (const tpl of templates) {
    const route = tpl.replace(/\$\{[^}]+\}/g, '[id]')
    assert.ok(pageExists(route), `redirectPath ${tpl} no tiene pagina en app/ (el jugador caeria en un 404 tras pagar)`)
  }
})
