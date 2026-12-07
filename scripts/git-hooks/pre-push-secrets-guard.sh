#!/usr/bin/env bash
# pre-push-secrets-guard.sh — block pushes containing credential patterns (#312, #8935)
#
# WHY THIS EXISTS
# ---------------
# Pre-commit guards fire on staged content but can be bypassed with --no-verify.
# This pre-push hook is the last gate before remote exposure — git runs it on
# every `git push` path regardless of how the commits were made. The push-range
# diff covers ALL new commits in the batch, so squash-merges and bulk agent
# pushes are fully covered.
#
# WHAT IT BLOCKS
# --------------
# Added lines containing high-confidence secret VALUE patterns:
#   sk-ant-api03-...    Anthropic production API key
#   sk-ant-oat01-...    Claude Code OAuth token (the prefix in use, #13715)
#   ghp_[36+ chars]     GitHub personal access token
#   AKIA[16 caps]       AWS access key ID
#   sk-proj-/sk-org-... OpenAI-style keys
#
# Added lines containing ANY value held in this machine's secrets vault
# (~/.openclaw/secrets/, override METIS_SECRETS_DIR) — exact literal match, on
# EVERY ref (main, autosync/*, recover/*, stash-archive/*) and in every mode (#8935).
# The five regexes above enumerate token FORMATS, so Discord, Notion, Cloudflare,
# Tailscale, Gmail app-password and fine-grained GitHub tokens all passed them while
# the git-sync daemon published the whole non-ignored tree every tick. Matching the
# vault's own values catches exactly the secrets this fleet holds, at one grep -F
# pass per push, and never fires on docs that merely describe a token format. Vault
# values live only in shell memory and pipes: never printed, never written to disk
# (the report names the vault ENTRY, never the value). Regexes stay as layer two
# (they cover secrets not yet vaulted). A non-secret vault entry (e.g. a public
# client id) is excluded by listing its relative path in <vault>/.prepush-ignore.
# Kill-switch: METIS_PREPUSH_VAULT_MATCH=0.
#
# Added lines in non-doc files with key ASSIGNMENT patterns (non-placeholder):
#   ANTHROPIC_API_KEY=<real-value>
#   OPENAI_API_KEY=<real-value>
#   (and variants: _SECRET, _TOKEN)
#
# ALLOWLIST
# ---------
# Files matching *.md, README*, or docs/ may reference key NAMES without VALUES
# (e.g. `export ANTHROPIC_API_KEY=your-key-here` in a setup guide). Actual key
# VALUE patterns (sk-ant-api03-, ghp_+36, AKIA+16) are ALWAYS blocked regardless
# of file type — a real key in a README is still a leak.
#
# To bypass for deliberate push of pattern text: git push --no-verify

set -u

ZERO="0000000000000000000000000000000000000000"
BLOCKED=0
TMPFILE=$(mktemp)
trap "rm -f $TMPFILE" EXIT

# Secret patterns as regex vars for bash's in-process `[[ =~ ]]` matcher. The
# scan runs per ADDED LINE across the whole push range, so a `echo "$x" | grep`
# per pattern forks 2 processes × N patterns × M lines — a 34k-line autosync
# snapshot spawned ~170k subprocesses and stalled the push for minutes, wedging
# the sync daemon (2026-07-13). `[[ =~ ]]` matches in-process (zero forks),
# turning that into microseconds. Same ERE patterns; bash 3.2 regcomp supports
# the intervals/alternation used here (verified). Reporting stays identical.
# Whole sk-ant- family: api03 (API key), oat01 (Claude Code OAuth, #13715), ort01, admin01.
RE_ANTHROPIC='sk-ant-(api|oat|ort|admin)[0-9]+-[A-Za-z0-9_-]{20,}'
RE_GHP='ghp_[A-Za-z0-9]{36,}'
RE_AKIA='AKIA[0-9A-Z]{16}'
RE_OPENAI='sk-(proj|org|svcacct)-[A-Za-z0-9_-]{32,}'
RE_PRIVKEY='-----BEGIN [A-Z ]*PRIVATE KEY-----'
# Assignment heuristic is case-INSENSITIVE (grep -i); matched under a localized
# `shopt -s nocasematch` so it never leaks into the file-type `case` statements.
RE_ASSIGN='(ANTHROPIC|OPENAI)_(API_KEY|SECRET|TOKEN)[[:space:]]*[=:][[:space:]]*["'"'"']?[^[:space:]<"'"'"']{8,}'

# --- #8935 vault-exact layer -------------------------------------------------
VAULT_DIR="${METIS_SECRETS_DIR:-$HOME/.openclaw/secrets}"

# Emit "<vault entry>\t<candidate value>" for every secret-shaped value in the
# vault, to STDOUT ONLY (the caller captures it into a shell variable). One perl
# process, no per-file forks. Candidates: bare lines, the right side of
# KEY=VALUE / `key: value`, and JSON string VALUES (never keys). Skipped:
# comments, PEM BEGIN/END armour, anything under 16 chars or containing
# whitespace (prose, not a token), bare email addresses, binary files, public
# keys, dotfiles, and entries listed in <vault>/.prepush-ignore.
# Also skipped, because they are identifiers that legitimately live in the repo
# (proven on real history 2026-10-14: an Atlas group/app id, a Tailscale OAuth
# client_id and iroh allowlist node ids all matched committed docs and would
# have wedged every push touching those files): values under an IDENTIFIER key
# (id, user, email, url, path, host, region, project, org, account, tenant...) unless
# the key also names a secret (key, secret, token, pass, private, credential,
# auth, cookie, session, sig), and entries named *allowlist*/*allow-list*/
# known_hosts* (lists of PUBLIC peer keys by definition).
# SE-8: plain-text env files that hold live secrets but are not in the vault yet. Their values
# join the vault-exact match so a commit of one is blocked (SE-C2 got through because the matcher
# knew vault values only). Colon-separated override: METIS_PREPUSH_EXTRA_SOURCES. Absent files skip.
EXTRA_SOURCES=()
_extra_default="$HOME/metis-os/projects/dashboard/.env:$HOME/metis-os/projects/metis-command/.env.local:$HOME/metis-os/infra/<<MACHINE_1_ID>>-services/postiz/.env:$HOME/code/goingon/.env:$HOME/.openclaw/.env"
IFS=':' read -r -a _extra_arr <<< "${METIS_PREPUSH_EXTRA_SOURCES:-$_extra_default}"
for _f in "${_extra_arr[@]}"; do [ -f "$_f" ] && EXTRA_SOURCES+=("$_f"); done
vault_candidates() {
    [ "${METIS_PREPUSH_VAULT_MATCH:-1}" = "1" ] || return 0
    [ -d "$VAULT_DIR" ] || return 0
    perl -MFile::Find -e '
        my $root = shift; my @extra = @ARGV; my %ign;
        if (open my $fh, "<", "$root/.prepush-ignore") { while (<$fh>) { chomp; s/\r$//; $ign{$_} = 1 if length } }
        sub emit { my ($n, $v) = @_;
            # A loopback origin (http://localhost:3377, http://127.0.0.1:8080/) is a dev address, never a secret.
            return if $v =~ m{^https?://(?:localhost|127\.0\.0\.1|\[::1\])(?::\d+)?/?$}i;
            print "$n\t$v\n" if length($v) >= 16 && $v !~ /\s/ && $v !~ /^[^@]+@[^@]+\.[A-Za-z]+$/ }
        sub emit_kv { my ($n, $k, $v) = @_;
            # SE-8: PUBLIC_/PUBLISHABLE keys (VAPID public key, Supabase publishable key) are meant to ship in client code.
            return if $k =~ /public|publishable/i && $k !~ /secret|private/i;
            # Auth.js prefixes every variable with AUTH_ (AUTH_MICROSOFT_ENTRA_ID_ID is the public app id,
            # AUTH_MICROSOFT_ENTRA_ID_SECRET the secret): judge the rest of the name, not the prefix (2026-11-16).
            (my $kk = $k) =~ s/^auth_//i;
            return if $k =~ /(^|[_.-])(ids?|user(name)?|login|email|e?mail|url|uri|path|host(name)?|endpoint|domain|region|zone|project|org|account|tenant|workspace|team|group|app)([_.-]|$)/i
                   && $kk !~ /key|secret|token|pass|pwd|private|credential|auth|cookie|session|sig/i;
            # camelCase address/name keys ("serverUrl", "issuer", "serverName"): the vaulted Claude login
            # carries public MCP server addresses under these, and they blocked a push on 2026-11-08.
            # Webhook/callback URLs stay scanned (a webhook URL is itself the secret).
            return if $k =~ /(url|uri|issuer|name)$/i
                   && $k !~ /key|secret|token|pass|pwd|private|credential|cookie|webhook|hook|callback/i;
            # OAuth client metadata endpoints (Google client JSON: token_uri, auth_uri, *_x509_cert_url) are public
            # URLs; "token" in the key kept them scanned and token_uri blocked every push on 2026-11-10.
            return if $k =~ /^(token|auth|revoke|device_authorization)_uri$|x509_cert_url$/i && $v =~ m{^https://[^?#\s]+$};
            emit($n, $v) }
        sub unq { my $v = shift; $v =~ s/^\s+|\s+$//g; $v =~ s/^(["\x27])(.*)\1$/$2/; $v }
        my $scan = sub { my ($f, $rel) = @_;
            return unless -f $f && -r _ && -s _ && -T $f;
            open my $fh, "<", $f or return; my @l = <$fh>; close $fh;
            return if grep { /PUBLIC KEY/ } @l;
            for my $l (@l) {
                $l =~ s/\r?\n$//; $l =~ s/^\s+|\s+$//g;
                next if $l eq "" || $l =~ /^#/ || $l =~ /^-----(BEGIN|END) /;
                if ($l =~ /^(?:export\s+)?([A-Za-z_]\w*)\s*=(.*)$/) { emit_kv($rel, $1, unq($2)); next }
                # plist/XML entries (a vaulted launchd plist blocked every push for 7 h on 2026-11-10 because its
                # bare "<key>ProgramArguments</key>" line matched a new launchd plist): a tag line is structure,
                # not a value (the DOCTYPE line also quotes a public DTD URL); only a <string> element carries
                # one, and a filesystem path or a reverse-DNS label (ai.metis.foo) under it is public, as is an
                # environment-variable NAME (CLAUDE_CODE_OAUTH_TOKEN as a ProgramArguments item: a task note
                # naming it blocked every push from 12:57 on 2026-11-12). Everything else inside <string> stays
                # a candidate.
                if ($l =~ /^</) {
                    if ($l =~ m{^<string>(.*)</string>$}) { my $v = $1;
                        emit($rel, $v) unless $v =~ m{^/} || $v =~ /^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*$/
                                              || $v =~ /^[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+$/ }
                    next;
                }
                if ($l =~ /"/) {
                    my $q = qr/"((?:[^"\\]|\\.)*)"/;
                    emit_kv($rel, $1, $2) while $l =~ /$q\s*:\s*$q/g;     # "key": "value"
                    # An array on this line keeps its key ("redirect_uris": [...]) so its items get the same
                    # key exemptions as a scalar: the "http://localhost:3377" redirect URI of a Google client
                    # JSON blocked a push of a README that names that dev port (2026-11-16).
                    my ($ak) = $l =~ /$q\s*:\s*\[/;
                    (my $rest = $l) =~ s/$q\s*:\s*(?:$q)?//g;              # drop pairs + bare keys
                    # array elements; a bare hostname (wildcards allowed) is skipped because list items carry no key for
                    # emit_kv to exempt (e.g. "hosts": [...] next to a password, 2026-10-17 false positive)
                    while ($rest =~ /$q/g) { my $v = $1;
                        next if $v =~ /^(?:[a-z0-9*](?:[a-z0-9*-]*[a-z0-9])?\.)+[a-z]{2,}$/i;
                        defined $ak ? emit_kv($rel, $ak, $v) : emit($rel, $v) }
                    next;
                }
                if ($l =~ /^([A-Za-z_][\w.-]*):\s+(.*)$/) { emit_kv($rel, $1, unq($2)); next }
                emit($rel, $l);
            }
        };
        find({ follow => 1, no_chdir => 1, wanted => sub {
            my $f = $File::Find::name; (my $rel = $f) =~ s{^\Q$root\E/}{};
            if (-d $f) { $File::Find::prune = 1 if $f ne $root && $rel =~ m{(^|/)\.}; return }
            return if $rel =~ m{(^|/)\.} || $rel =~ /\.pub$/ || $ign{$rel};
            return if $rel =~ m{(^|/)([^/]*allow-?list[^/]*|known_hosts[^/]*)$}i;
            $scan->($f, $rel);
        } }, $root);
        # SE-8: env files outside the vault (dotfiles, so find() skips them) scanned by the same rules.
        for my $f (@extra) { (my $b = $f) =~ s{.*/(?:([^/]+/)?)([^/]+)$}{$1$2}; $scan->($f, "extra:$b") }
    ' "$VAULT_DIR" ${EXTRA_SOURCES[@]+"${EXTRA_SOURCES[@]}"} 2>/dev/null
}
VAULT_TSV=$(vault_candidates)

# Report "<path>: value of vault entry '<entry>'" for every ADDED line of the
# --unified=0 diff in $1 that holds a vault value. perl compiles the values into
# one literal alternation (a trie), so cost is one pass over the diff however
# many values the vault holds (40k lines x 200 values: ~0.05s, where BSD
# grep -F -f took 3s). Values reach perl through process substitution (a pipe),
# never argv/env/disk, and only path + entry name are ever printed.
vault_scan() {
    [ -n "$VAULT_TSV" ] || return 0
    local hits path entry
    hits=$(perl -e '
        open my $vf, "<", shift or exit 0; my %name;
        while (<$vf>) { chomp; my ($n, $v) = split /\t/, $_, 2; $name{$v} = $n if defined $v && length $v }
        exit 0 unless %name;
        my $alt = join "|", map { quotemeta } sort { length $b <=> length $a } keys %name;
        my $re = qr/($alt)/; my ($file, %seen);
        open my $df, "<", shift or exit 0;
        while (<$df>) {
            if (/^\+\+\+ b\/(.*)$/) { $file = $1; next }
            next if /^\+\+\+/ || !/^\+/;
            while (/$re/g) { my $o = "$file\t$name{$1}"; print "$o\n" unless $seen{$o}++ }
        }
    ' <(printf '%s\n' "$VAULT_TSV") "$1" 2>/dev/null)
    [ -n "$hits" ] || return 0
    while IFS="$(printf '\t')" read -r path entry; do
        echo "  $path: contains the value of vault entry '$entry' (value not shown)" >&2
    done <<< "$hits"
    BLOCKED=1
}

process_range() {
    local remote_sha="$1"
    local local_sha="$2"
    local mode="${3:-full}"   # "values_only": VALUE patterns only (autosync snapshots)
    local range=""

    if [ "$remote_sha" = "$ZERO" ]; then
        # New branch — scan only commits not already on any remote-tracking ref.
        oldest_new=$(git log --format="%H" --not --remotes "$local_sha" 2>/dev/null | tail -1)
        if [ -z "$oldest_new" ]; then
            return 0  # All commits already on remote, nothing new to scan
        fi
        parent=$(git rev-parse "${oldest_new}^" 2>/dev/null)
        if [ -n "$parent" ]; then
            range="${parent}..${local_sha}"
        else
            # Root commit — scan against empty tree
            range="4b825dc642cb6eb9a060e54bf8d69288fbee4904..${local_sha}"
        fi
    else
        range="${remote_sha}..${local_sha}"
    fi

    git diff --unified=0 --no-color "$range" > "$TMPFILE" 2>/dev/null || return 0

    # Vault-exact layer first: every ref, every mode, no path allowlist (#8935).
    vault_scan "$TMPFILE"

    local current_file=""
    while IFS= read -r line; do
        # Track current file from diff header
        if [[ "$line" == "+++ b/"* ]]; then
            current_file="${line#+++ b/}"
            continue
        fi
        # Only inspect added lines; skip diff file headers
        [[ "$line" != "+"* ]] && continue
        [[ "$line" == "+++"* ]] && continue
        content="${line:1}"

        # --- ALLOWLIST: the secrets-guard's OWN test fixtures must contain
        #     fabricated key patterns (the AKIA / sk-ant / ghp_ literals) to
        #     test detection. Excluding this one file by EXACT path keeps
        #     VALUE-pattern blocking strict everywhere else. Add new fixture
        #     files here explicitly if ever needed — never a broad tests/ glob. ---
        case "$current_file" in
            tests/test_secrets_guard.py) continue ;;
            # /security-review's scanner tests (#767, e1bebac88): fabricated fixtures —
            # a truncated RSA header + dummy ghp_aBcDeF… token — must exist to test
            # detection. Audited 2026-07-16: no real credential. Exact path only.
            tests/test_security_review.py) continue ;;
            # Recovered forge lane-output for #312: reproduces this guard's OWN source +
            # a fabricated self-test fixture (sk-proj-abcdef… that creates a fake leak.txt).
            # Verified contains no real credential — exact path only, never a glob (T-SYNC-14).
            workspace/state/lane-outputs/2026-06-12-312-secrets-prepush-guard.md) continue ;;
        esac

        # --- Strip base64 data-URI payloads (inline video/images in staged previews): random
        #     base64 hits AKIA[0-9A-Z]{16} by chance (demo-motion-review.html blocked every push
        #     of main 2026-10-14). A real key inside the payload is binary-encoded, not literal. ---
        if [[ $content == *";base64,"* ]]; then
            content=$(printf '%s' "$content" | sed -E 's#data:[^;,"]*;base64,[A-Za-z0-9+/=]+#data:BASE64#g')
        fi

        # --- VALUE patterns: always block regardless of file type ---

        if [[ $content =~ $RE_ANTHROPIC ]]; then
            echo "  $current_file: Anthropic key/OAuth token value (sk-ant-...)" >&2
            BLOCKED=1
        fi

        if [[ $content =~ $RE_GHP ]]; then
            echo "  $current_file: GitHub personal access token (ghp_...)" >&2
            BLOCKED=1
        fi

        if [[ $content =~ $RE_AKIA ]]; then
            echo "  $current_file: AWS access key ID (AKIA...)" >&2
            BLOCKED=1
        fi

        if [[ $content =~ $RE_OPENAI ]]; then
            echo "  $current_file: OpenAI-style key value (sk-proj-/sk-org-...)" >&2
            BLOCKED=1
        fi

        if [[ $content =~ $RE_PRIVKEY ]]; then
            echo "  $current_file: private key block (-----BEGIN ... PRIVATE KEY-----)" >&2
            BLOCKED=1
        fi

        # values_only mode (autosync snapshots): VALUE patterns above are
        # false-positive-free, so they run; the ASSIGNMENT heuristics below
        # were the false-positive source that motivated the old blanket skip.
        [ "$mode" = "values_only" ] && continue

        # --- ASSIGNMENT patterns: skip doc files (setup guides may reference names) ---
        case "$current_file" in
            *.md|README*|readme*|CONTRIBUTING*|docs/*|*.txt|*.rst) continue ;;
        esac

        shopt -s nocasematch; _assign_hit=0
        [[ $content =~ $RE_ASSIGN ]] && _assign_hit=1
        shopt -u nocasematch
        if [ "$_assign_hit" = 1 ]; then
            val=$(echo "$content" | grep -oiE '[=:][[:space:]]*["'"'"']?[^[:space:]<"'"'"']{8,}' | head -1 | sed "s/^[=:][[:space:]]*[\"']\{0,1\}//")
            if ! echo "$val" | grep -qiE '(your|<[a-z]|placeholder|example|xxx+|\.\.\.+|test|fake|changeme|insert[-_]?key)'; then
                echo "  $current_file: API key assignment with non-placeholder value" >&2
                BLOCKED=1
            fi
        fi

    done < "$TMPFILE"
}

while IFS=" " read -r local_ref local_sha remote_ref remote_sha; do
    [ "$local_sha" = "$ZERO" ] && continue  # branch deletion, nothing to scan
    case "$remote_ref" in
        # Source-snapshot mirrors: assignment heuristics off (false-positive
        # prone on snapshots), but real secret VALUES are never legitimate —
        # the 2026-06-25 autosync/<<MACHINE_1_ID>> private-key leak rode this exemption.
        refs/heads/autosync/*) process_range "$remote_sha" "$local_sha" values_only; continue ;;
    esac
    process_range "$remote_sha" "$local_sha"
done

if [ "$BLOCKED" -ne 0 ]; then
    echo "" >&2
    echo "✗ PUSH BLOCKED (#312): credential patterns detected in push range." >&2
    echo "  Remove or rotate the credentials before pushing." >&2
    echo "  See: docs/process/secrets-management.md (if it exists)." >&2
    echo "  Not-secret vault entry? List its path in <vault>/.prepush-ignore (#8935)." >&2
    echo "  To bypass deliberately: git push --no-verify" >&2
    exit 1
fi

exit 0
