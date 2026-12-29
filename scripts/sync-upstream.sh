#!/usr/bin/env bash
#
# sync-upstream.sh - Riporta questo fork in linea con tashfeenahmed/freellmapi.
#
# Fa il merge di upstream/main sul ramo locale, risolvendo automaticamente i
# conflitti "meccanici" noti (union dei key i18n nei locale JSON), lasciando
# irrisolti i conflitti sostanziali (AnalyticsPage, config, test) da sistemare a mano.
# Poi corre i test e, se tutto è verde e passa --push, spinge su origin/main
# SOLO a fast-forward (mai force).
#
# USO:
#   ./scripts/sync-upstream.sh                 # merge + test, NON spinge
#   ./scripts/sync-upstream.sh --push          # ...e spinge su origin/main (solo fast-forward)
#   ./scripts/sync-upstream.sh --full          # test server COMPLETI (lenti) invece di quelli mirati
#   ./scripts/sync-upstream.sh --no-tests      # merge (e push) senza correre i test
#
# PREREQUISITI:
#   - remoto "upstream" configurato (tashfeenahmed/freellmapi)
#   - sul ramo "main", working tree pulito
#   - dipendenze installate: `npm install` (necessario solo se corri i test)
#
# COMPORTAMENTO CON I CONFLITTI:
#   - file i18n (client/src/i18n/locales/*.json): risolto in automatico come
#     UNION dei key (entrambi i lati), validato con JSON.parse. Se la validazione
#     fallisce, il file viene LASCIRATO in conflitto.
#   - tutti gli altri file: lasciati in conflitto, stampati in lista per la risoluzione
#     manuale. Lo script si FERMA senza commit/push.
#
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PUSH=0
FULL_TESTS=0
RUN_TESTS=1
for arg in "$@"; do
  case "$arg" in
    --push)       PUSH=1 ;;
    --full)       FULL_TESTS=1 ;;
    --no-tests)   RUN_TESTS=0 ;;
    -h|--help)    grep '^#' "$0" | sed 's/^#//;s/^ //'; exit 0 ;;
    *) echo "flag sconosciuto: $arg" >&2; exit 2 ;;
  esac
done

note() { printf '\n\033[1;34m== %s ==\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m  ok\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  attendo\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31m  errore\033[0m %s\n' "$*" >&2; }

# ---- precondizioni ---------------------------------------------------------
note "Precondizioni"
[ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || { fail "devi essere sul ramo main (ora: $(git rev-parse --abbrev-ref HEAD))"; exit 2; }
git rev-parse --verify upstream/main >/dev/null 2>&1 || { fail "manca il ramo remoto upstream/main (configura il remoto 'upstream')"; exit 2; }
if [ -n "$(git status --porcelain)" ]; then
  fail "working tree non pulito. Commit o riaccia gli scartati:"; git status --short; exit 2
fi
ok "ramo main, working tree pulito, upstream presente"

# ---- fetch -----------------------------------------------------------------
note "Fetch"
git fetch upstream --tags || { fail "fetch upstream fallito"; exit 1; }
git fetch origin || warn "fetch origin fallito (proseguo)"
ok "fetch completato"

BEHIND="$(git rev-list --count main..upstream/main)"
if [ "$BEHIND" -eq 0 ]; then
  ok "già in linea: main contiene tutto upstream/main (0 commit indietro)"
  # anche così, se chiesto, provo il push (es. per pubblicare un merge già fatto)
else
  warn "main è indietro di $BEHIND commit rispetto a upstream/main"
fi

# ---- merge -----------------------------------------------------------------
note "Merge di upstream/main in main"
git merge --no-commit --no-ff upstream/main >/dev/null 2>&1
MERGE_RC=$?
# In mezzo a un merge con conflitti, git lascia MERGE_HEAD. Se nessun conflitto,
# il merge è già completo (MERGE_HEAD c'è ma indice pulito) oppure è no-op.
if [ -f .git/MERGE_HEAD ] && [ -n "$(git diff --name-only --diff-filter=U)" ]; then
  CONFLICTS="$(git diff --name-only --diff-filter=U)"
  warn "conflitti da risolvere:"; echo "$CONFLICTS" | sed 's/^/    - /'
else
  ok "merge pulito (o già in linea), nessun conflitto"
fi

# ---- auto-risolvere i conflitti i18n (union key, validato) ------------------
if [ -n "${CONFLICTS:-}" ]; then
  note "Auto-risoluzione locale i18n (union dei key, validazione JSON)"
  # Per ogni file locale in conflitto: unione dei key di ENTRAMBI i lati di ogni
  # blocco di conflitto (le righe di HEAD + le righe di upstream), con una
  # virgola tra i due blocchi se serve. Validazione finale con JSON.parse: se il
  # risultato non è JSON valido, il file viene LASCIRATO in conflitto (a mano).
  resolve_i18n() {
    local f="$1"
    node -e '
      const { readFileSync, writeFileSync } = require("fs");
      const f = process.argv[1];
      const lines = readFileSync(f, "utf8").split("\n");
      const out = []; let i = 0;
      while (i < lines.length) {
        if (lines[i].startsWith("<<<<<<<")) {
          let j = i + 1; while (!lines[j].startsWith("=======")) j++;
          let k = j + 1; while (!lines[k].startsWith(">>>>>>>")) k++;
          const head = lines.slice(i + 1, j);
          const up   = lines.slice(j + 1, k);
          let merged = head.slice();
          const lastHead = head.filter(l => l.trim() !== "").pop();
          const hasUp    = up.some(l => l.trim() !== "");
          if (lastHead && hasUp && !lastHead.trimEnd().endsWith(",") && !lastHead.trimEnd().endsWith("{")) {
            const li = merged.findIndex(l => l === lastHead);
            if (li >= 0) merged[li] = lastHead.trimEnd() + ",";
          }
          out.push(...merged, ...up);
          i = k + 1; continue;
        }
        out.push(lines[i]); i++;
      }
      const cand = out.join("\n");
      try { JSON.parse(cand); } catch { process.exit(3); }
      writeFileSync(f, cand);
    ' "$f"
  }

  I18N_CONFLICTS="$(echo "$CONFLICTS" | grep -E 'locales/.*\.json$' || true)"
  if [ -n "$I18N_CONFLICTS" ]; then
    for f in $I18N_CONFLICTS; do
      if resolve_i18n "$f"; then
        git add "$f"
        ok "i18n risolto: $f"
      else
        warn "i18n NON risolvibile in automatico (JSON): $f — rimani a mano"
      fi
    done
  fi
fi

# ---- conflitti rimanenti? --------------------------------------------------
REMAINING="$(git diff --name-only --diff-filter=U || true)"
if [ -n "$REMAINING" ]; then
  note "Conflitti ancora da risolvere a mano"
  echo "$REMAINING" | sed 's/^/    - /'
  fail "ci sono conflitti sostanziali irrisolti. Sistema i file sopra (tieni DENTRO le tue feature: client-profile analytics), poi:"
  echo "      git add <file> && git commit        # completa il merge"
  echo "      ./scripts/sync-upstream.sh --push    # rilancia per test + push (o pusha a mano)"
  exit 1
fi

# ---- commit del merge ------------------------------------------------------
if [ -f .git/MERGE_HEAD ]; then
  git commit --no-verify -m "Merge upstream/main (sync automatico via scripts/sync-upstream.sh)" >/dev/null
  ok "merge commit creato: $(git rev-parse --short HEAD)"
fi

# ---- test ------------------------------------------------------------------
if [ "$RUN_TESTS" -eq 1 ]; then
  note "Test"
  # i18n: validazione key/loCALE (rapido)
  ( cd client && node scripts/check-i18n.mjs ) || { fail "check i18n fallito"; exit 1; }
  ok "i18n ok"

  if [ "$FULL_TESTS" -eq 1 ]; then
    ( cd server && npx vitest run --pool=forks --fileParallelism=false ) || { fail "test server (full) falliti"; exit 1; }
    ok "test server (full) ok"
  else
    ( cd server && npx vitest run --pool=forks --fileParallelism=false \
        __tests__/routes/analytics.test.ts \
        __tests__/routes/analytics-wrapped-video.test.ts \
        __tests__/routes/client-profiles.test.ts \
        __tests__/services/backup-restore-after-update.test.ts \
        __tests__/db/migrate/roundtrip.test.ts \
        __tests__/routes/mcp.test.ts ) || { fail "test server (mirati) falliti"; exit 1; }
    ok "test server (mirati) ok"
  fi

  ( cd client && npx vitest run ) || { fail "test client falliti"; exit 1; }
  ok "test client ok"
fi

# ---- push (solo fast-forward) ---------------------------------------------
if [ "$PUSH" -eq 1 ]; then
  note "Push su origin/main"
  git fetch origin --quiet
  if git merge-base --is-ancestor origin/main HEAD; then
    git push origin main && ok "push completato: origin/main ora a $(git rev-parse --short HEAD)"
  else
    fail "origin/main NON è antenato di HEAD (divergenza). Non forzo."
    echo "    Controlla: git log --oneline HEAD..origin/main"
    echo "    Se il diverge è solo il sync, valuta: git merge origin/main e poi riprova con --push"
    exit 1
  fi
else
  note "Niente push (non hai passato --push)"
  ok "merge + test ok. Per pubblicare: ./scripts/sync-upstream.sh --push"
fi

ok "Fatto."
