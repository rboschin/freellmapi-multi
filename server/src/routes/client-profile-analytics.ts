/**
 * Fork-specific analytics routes for client-profile tracking.
 *
 * These routes are registered by importing this module and calling
 * registerClientProfileRoutes(router) in server/src/routes/analytics.ts.
 * When this file does not exist (upstream-only deployment) the no-op paths
 * in analytics.ts remain active.
 *
 * IMPORTANT: this module must NOT import from analytics.ts to avoid a circular
 * dependency. getSinceTimestamp is duplicated here (simple stateless helper).
 */
import type { Router, Request, Response } from 'express';
import { getDb } from '../db/index.js';

const toSqliteDateTime = (timestamp: number) =>
  new Date(timestamp).toISOString().slice(0, 19).replace('T', ' ');
const ALL_TIME_SINCE = '0000-01-01 00:00:00';

function getSinceTimestamp(range: string): string {
  const now = Date.now();
  switch (range) {
    case 'all':
      return ALL_TIME_SINCE;
    case '24h':
      return toSqliteDateTime(now - 24 * 60 * 60 * 1000);
    case '30d':
      return toSqliteDateTime(now - 30 * 24 * 60 * 60 * 1000);
    case '90d':
      return toSqliteDateTime(now - 90 * 24 * 60 * 60 * 1000);
    case '7d':
    default:
      return toSqliteDateTime(now - 7 * 24 * 60 * 60 * 1000);
  }
}

// Re-export so analytics.ts can call it without circular issues
export function timelineBucketing(req: Request) {
  const range = (req.query.range as string) ?? '7d';
  const interval = (req.query.interval as string) ?? (range === '24h' ? 'hour' : 'day');
  const since = getSinceTimestamp(range);
  const dateFormat = interval === 'hour' ? '%Y-%m-%dT%H:00:00' : '%Y-%m-%d';

  // tzOffset: viewer's local offset from UTC in minutes (480 = UTC+8), sent by
  // the browser. Present when the client sends a sane number, 0 otherwise.
  const rawOffset = Number(req.query.tzOffset);
  const tzOffset = Number.isInteger(rawOffset) && rawOffset >= -720 && rawOffset <= 840 ? rawOffset : 0;
  const tzModifier = `${tzOffset >= 0 ? '+' : '-'}${Math.abs(tzOffset)} minutes`;

  return { since, dateFormat, tzModifier };
}

export function registerClientProfileRoutes(router: Router): void {
  // Stats grouped by client profile.
  router.get('/by-client-profile', (_req: Request, res: Response) => {
    const range = (_req.query.range as string) ?? '7d';
    const since = getSinceTimestamp(range);
    const db = getDb();

    const rows = db.prepare(`
      SELECT
        r.client_profile_id as profile_id,
        p.name as name,
        COUNT(*) as requests,
        SUM(CASE WHEN r.status = 'success' THEN 1 ELSE 0 END) * 100.0 / NULLIF(SUM(CASE WHEN r.status <> 'canceled' THEN 1 ELSE 0 END), 0) as success_rate,
        AVG(r.latency_ms) as avg_latency_ms,
        SUM(r.input_tokens) as total_input_tokens,
        SUM(r.output_tokens) as total_output_tokens
      FROM requests r
      LEFT JOIN client_profiles p ON p.id = r.client_profile_id
      WHERE r.client_profile_id IS NOT NULL AND r.created_at >= ?
      GROUP BY r.client_profile_id
      ORDER BY requests DESC
      LIMIT 50
    `).all(since) as any[];

    res.json(rows.map(r => ({
      profileId: r.profile_id,
      name: r.name ?? null,
      requests: r.requests,
      successRate: Math.round((r.success_rate ?? 0) * 10) / 10,
      avgLatencyMs: Math.round(r.avg_latency_ms),
      totalInputTokens: r.total_input_tokens ?? 0,
      totalOutputTokens: r.total_output_tokens ?? 0,
    })));
  });

  // Usage timeline grouped by client profile.
  router.get('/by-client-profile-timeline', (req: Request, res: Response) => {
    const { since, dateFormat, tzModifier } = timelineBucketing(req);
    const db = getDb();

    const rows = db.prepare(`
      SELECT
        strftime(?, r.created_at, ?) as timestamp,
        r.client_profile_id as profile_id,
        p.name as name,
        COUNT(*) as requests,
        SUM(CASE WHEN r.status = 'success' THEN 1 ELSE 0 END) as success_count,
        SUM(CASE WHEN r.status = 'error' THEN 1 ELSE 0 END) as error_count
      FROM requests r
      LEFT JOIN client_profiles p ON p.id = r.client_profile_id
      WHERE r.client_profile_id IS NOT NULL AND r.created_at >= ?
      GROUP BY timestamp, r.client_profile_id
      ORDER BY timestamp ASC
    `).all(dateFormat, tzModifier, since) as any[];

    res.json(rows.map(r => ({
      timestamp: r.timestamp,
      profileId: r.profile_id,
      name: r.name ?? null,
      requests: r.requests,
      successCount: r.success_count,
      errorCount: r.error_count,
    })));
  });

  // Timeline for a specific client profile.
  router.get('/by-client-profile/:profileId/timeline', (req: Request, res: Response) => {
    const { since, dateFormat, tzModifier } = timelineBucketing(req);
    const profileId = Number(req.params.profileId);
    const db = getDb();

    if (!Number.isInteger(profileId)) {
      res.status(400).json({ error: 'invalid profile id' });
      return;
    }

    const rows = db.prepare(`
      SELECT
        strftime(?, created_at, ?) as timestamp,
        COUNT(*) as requests
      FROM requests
      WHERE client_profile_id = ? AND created_at >= ?
      GROUP BY timestamp
      ORDER BY timestamp ASC
    `).all(dateFormat, tzModifier, profileId, since) as any[];

    res.json(rows);
  });
}
