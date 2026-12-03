/**
 * Custom hooks for the rboschin/freellmapi-multi fork.
 *
 * This file is the extension point between upstream code and fork-specific
 * behaviour.  Upstream imports these functions; in this fork they carry real
 * implementations.  When merging from upstream, changes to this file are the
 * only places where fork-specific logic lives, keeping the diff minimal.
 */

// ---------------------------------------------------------------------------
// Request logging extensions
// ---------------------------------------------------------------------------

/** Extra columns appended to the `requests` table INSERT.
 *  In this fork: adds `client_profile_id` so every inference request is
 *  tagged with the client-profile that triggered it. */
export function getCustomRequestInsertColumns(): string[] {
  return ['client_profile_id'];
}

/** Extra positional parameters that must be passed alongside the standard
 *  logRequest arguments. Must align 1:1 with getCustomRequestInsertColumns(). */
export function getCustomRequestInsertValues(
  _db: ReturnType<import('../db/index.js')['getDb']>,
  clientProfileId: number | null,
): unknown[] {
  return [clientProfileId];
}

/** Extra columns appended to the `request_hourly` UPSERT.
 *  In this fork: adds `client_profile_id` so hourly aggregates can be
 *  grouped per profile. */
export function getCustomHourlyUpsertColumns(): string[] {
  return ['client_profile_id'];
}

/** Conflict target expression for the `request_hourly` ON CONFLICT clause.
 *
 * SQLite treats NULLs as distinct inside a PRIMARY KEY, so we collapse them
 * onto a sentinel value (-1) with ifnull() so the unique index can actually
 * merge rows that have no profile assigned. */
export function getCustomHourlyConflictTarget(): string {
  return 'ifnull(client_profile_id, -1)';
}

/** Extra bound values for the request_hourly ON CONFLICT update.
 *  Must align 1:1 with getCustomHourlyUpsertColumns(). */
export function getCustomHourlyUpsertValues(
  _isSuccess: number,
  _isError: number,
  _inputTokens: number,
  _outputTokens: number,
): unknown[] {
  return [];
}
