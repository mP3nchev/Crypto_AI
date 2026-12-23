// Compares an answer with openapi.yaml: is the status listed for the route, and has the body the described shape.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { parse } from 'yaml';

export const spec = parse(readFileSync(join(import.meta.dirname, '../openapi.yaml'), 'utf8'), { merge: true });
const real = (x: any): any => x?.$ref ? real(x.$ref.slice(2).split('/').reduce((o: any, k: string) => o[k], spec)) : x;
function fits(v: any, schema: any, at = 'body'): string[] {
  const s = real(schema), type = v === null ? 'null' : Array.isArray(v) ? 'array' : typeof v;
  if (s.type && !(s.type === type || s.type === 'integer' && Number.isSafeInteger(v))) return [`${at} is ${type}, not ${s.type}`];
  if (s.enum && !s.enum.includes(v)) return [`${at} is ${v}`];
  if (s.type === 'array') return v.flatMap((x: any, i: number) => fits(x, s.items, `${at}[${i}]`));
  if (s.type !== 'object') return [];
  return [...(s.required ?? []).filter((k: string) => !(k in v)).map((k: string) => `${at}.${k} is missing`),
    ...Object.keys(v).flatMap((k) => s.properties?.[k] ? fits(v[k], s.properties[k], `${at}.${k}`) : s.additionalProperties === false ? [`${at}.${k} is not described`] : [])];
}
export type Seen = { status: number; text: string; headers: Record<string, string | string[] | undefined> };
export const observed = new Map<string, Set<number>>(); // "POST /api/login" -> statuses
export function differs(method: string, url: string, a: Seen): string[] {
  const path = url.split('?')[0], route = spec.paths[path]?.[method.toLowerCase()], name = `${method} ${path}`;
  const json = () => { try { return JSON.parse(a.text); } catch { return undefined; } };
  if (a.status === 404 && json()?.code === 'NOT_FOUND') return fits(json(), spec.components.schemas.Error); // no such route on this port
  if (!route) return a.status === 404 || a.status === 401 || a.status === 403 ? fits(json() ?? '', spec.components.schemas.Error) : [`${name} is not described and answers ${a.status}`];
  const answer = real(route.responses[a.status]);
  if (!answer) return [`${name}: ${a.status} is not described: ${a.text.slice(0, 200)}`];
  observed.set(name, (observed.get(name) ?? new Set()).add(a.status));
  const out = Object.entries<any>(answer.headers ?? {}).filter(([h, d]) => d.required && a.headers[h.toLowerCase()] === undefined).map(([h]) => `${name} ${a.status}: no ${h}`);
  if (!answer.content) return a.text ? [...out, `${name} ${a.status}: a body`] : out;
  if (!/^application\/json/.test(String(a.headers['content-type']))) out.push(`${name} ${a.status}: ${a.headers['content-type']}`);
  const v = json(); if (v === undefined) return [...out, `${name} ${a.status}: not JSON`];
  return [...out, ...fits(v, answer.content['application/json'].schema).map((x) => `${name} ${a.status}: ${x}`)];
}
