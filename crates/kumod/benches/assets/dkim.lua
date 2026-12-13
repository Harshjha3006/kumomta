-- KumoMTA DKIM module
-- This module provides DKIM signing capabilities using keys stored on disk.

local kumo = require 'kumo'

-- Directory path for DKIM key files
local DKIM_KEYS_DIR = assert(INJECTION_BENCH_ASSETS) .. '/keys'

-- Default headers to sign
local default_signed_headers = {
  'from',
  'to',
  'message-id',
  'date',
  'subject',
  'content-type',
  'mime-version',
  'list-unsubscribe',
  'list-unsubscribe-post',
}

-- Reads DKIM key files from disk and builds a map keyed by domain.
-- Key files are named as: <selector>_<domain>.key
--
-- One bulk glob of the whole directory (never a per-domain glob). The
-- sender-controlled From: domain is never interpolated into a filesystem
-- glob pattern or path -- it is only ever used as a plain Lua table key
-- (pure string equality). This removes the domain-into-filesystem-pattern
-- injection surface entirely, rather than relying on a regex allow-list to
-- catch every case (*, ?, [], .., /, control characters, etc.).
--
-- All candidates per domain are kept (not overwritten), since key rotation
-- with overlap is expected to produce more than one valid key file for a
-- domain at a time.
local function load_key_map()
  local by_domain = {}

  local paths = kumo.fs.uncached_glob(DKIM_KEYS_DIR .. '/*.key')

  for _, path in ipairs(paths) do
    -- Extract just the filename from the full path
    local file_name = path:match('([^/]+)$')
    -- Remove .key extension
    local name_without_ext = file_name and file_name:match('(.+)%.key$')

    if name_without_ext then
      -- Parse "<selector>_<domain>" from the basename.
      -- Use pattern so selectors with underscores are handled correctly.
      local selector, domain = name_without_ext:match('^(.-)_(.+)$')
      if selector and domain then
        domain = domain:lower()
        by_domain[domain] = by_domain[domain] or {}
        table.insert(by_domain[domain], { selector = selector, key_file = path })
      else
        kumo.log_error('dkim: could not parse selector/domain from key filename: ', tostring(file_name))
      end
    else
      -- Unexpected file name in DKIM_KEYS_DIR; ignore but log for visibility
      kumo.log_debug('dkim: skipping non-key file in DKIM_KEYS_DIR: ', tostring(file_name))
    end
  end

  return by_domain
end

-- Chooses which key file to use when a domain has more than one valid
-- candidate (planned key rotation with overlap). Both keys are valid DKIM
-- keys -- this is not an error condition. There is nothing to rank between
-- them, so just take the first one seen; informational log only, never a
-- warning.
--
-- Note: candidates[1] is just whichever file uncached_glob's underlying
-- directory walk happens to return first
local function select_key(domain, candidates)
  if #candidates > 1 then
    kumo.log_info(
      'dkim: multiple valid keys for domain ', domain,
      ' (', tostring(#candidates), '); using ', candidates[1].key_file
    )
  end
  return candidates[1]
end

-- Attempts to build a signer for the given already-selected key entry.
-- Wrapped in pcall because reading/parsing the key file can fail (corrupt
-- PEM, or the file vanished/rotated out between the glob that populated
-- _key_map and this read).
--
-- ttl governs how long kumod's own global signer/key cache keeps this entry
-- before re-reading the key file from disk (kumod's own default is 300s).
local function build_signer(dkim_domain, entry)
  return pcall(kumo.dkim.rsa_sha256_signer, {
    domain   = dkim_domain,
    selector = entry.selector,
    headers  = default_signed_headers,
    key      = entry.key_file,
    ttl      = '1h',
  })
end

-- Per-Lua-context state. A plain Lua local inside this module instance --
-- nothing here is shared across the dkimsign threads, so there is no
-- structure for a memoize-style mutex/capacity contention to occur on.
local _key_map = nil  -- domain -> array of {selector, key_file} candidates; nil = not loaded yet

local dkim = {}

-- Sign a message with DKIM using the default signed headers.
-- @param msg    The KumoMTA message object
-- @param domain Domain to use for signing; caller (try_sign) already validated
--               this is non-empty before calling.
-- @return true on success; false, err_string on failure
function dkim.sign_message(msg, domain)
  local dkim_domain = domain:lower()

  if not _key_map then
    _key_map = load_key_map()
  end

  local candidates = _key_map[dkim_domain]
  if not candidates or #candidates == 0 then
    -- Could be genuinely missing, or the map is stale because a key was just
    -- added; reload once before giving up so new keys are usable immediately
    -- (no restart, no waiting for a config epoch).
    _key_map = load_key_map()
    candidates = _key_map[dkim_domain]
  end

  if not candidates or #candidates == 0 then
    kumo.log_error('dkim: no DKIM key found for domain ', dkim_domain)
    return false, 'no key for domain'
  end

  local entry = select_key(dkim_domain, candidates)
  local ok, signer = build_signer(dkim_domain, entry)

  if not ok then
    -- The selected key file may have vanished/rotated out between the glob
    -- that populated _key_map and this read (TOCTOU), or _key_map's entry
    -- for this domain is simply stale. Reload once with a fresh view of the
    -- directory and retry before giving up -- same "reload once" treatment
    -- as the missing-domain case above, so a mid-flight rotation doesn't
    -- get stuck failing on a stale entry.
    kumo.log_error(
      'dkim: failed to build signer for ', dkim_domain, ' using ', entry.key_file,
      ': ', tostring(signer), '; reloading key map and retrying once'
    )
    _key_map = load_key_map()
    candidates = _key_map[dkim_domain]
    if candidates and #candidates > 0 then
      entry = select_key(dkim_domain, candidates)
      ok, signer = build_signer(dkim_domain, entry)
    else
      ok, signer = false, 'no key for domain after reload'
    end
  end

  if not ok then
    kumo.log_error('dkim: failed to build signer for ', dkim_domain, ' after reload: ', tostring(signer))
    return false, 'signer build failed'
  end

  msg:dkim_sign(signer)
  return true
end

-- Helper function to safely check and sign a message.
-- This can be called from existing event handlers.
-- @return true on success; false, err_string on failure (caller must act on this)
function dkim.try_sign(msg)
  if not msg then return false, 'no message' end
  -- One from_header() call per message (original called it up to 3x)
  local from = msg:from_header()
  if not from or not from.domain or from.domain == '' then
    return false, 'no From domain'
  end
  return dkim.sign_message(msg, from.domain)
end

return dkim
