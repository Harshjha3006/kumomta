-- Snapshot of the message processing module used by the VM benchmarks.
-- Messages that are identified as coming from HTTP injection are passed
-- here from init.lua.

local kumo = require 'kumo'

-- Build X-MSFBL header value (single line). KumoMTA folds long headers when append_header(..., true) is used.
local function get_msfbl_value(msg, metadata)
  local rcpt = msg:recipient()
  local r
  if type(rcpt) == 'table' and rcpt[1] then
    r = rcpt[1].email or tostring(rcpt[1])
  else
    r = (rcpt and (rcpt.email or tostring(rcpt))) or ''
  end
  local message_id = (metadata and metadata.mi) or msg:get_meta('message_id') or ''
  local campaign_id = (metadata and metadata.me) or msg:get_meta('x_campaign_id') or  ''
  local binding_grp = msg:get_meta('tenant') or ''
  local encrypt = (metadata and metadata.encrypt) or ''
  local payload = {
    r = r,
    message_id = message_id,
    campaign_id = campaign_id,
    g = binding_grp,
    rcpt_meta = { encrypt = encrypt },
    b = binding_grp,
  }
  local ok, json_str = pcall(kumo.serde.json_encode, payload)
  if not ok or not json_str then
    kumo.log_error("Failed to encode X-MSFBL payload into JSON: " .. tostring(json_str))
    return nil
  end

  local ok, b64 = pcall(kumo.encode.base64_encode, json_str)
  if not ok then
    kumo.log_error("Failed to encode X-MSFBL Payload into base64: " .. tostring(b64))
    return nil
  end

  return 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=|' .. b64
end

-- Manual, foldable replacement for kumod's native X-KumoRef supplemental
-- trace header (kumo.apply_supplemental_trace_header / trace_headers).
-- KumoMTA's own implementation writes this header via prepend_header with
-- no line-folding, so a long `encrypt` value can push the line past the
-- RFC 5321 998-byte hard limit and bounce the message with
-- "500 5.2.3 line too long". append_header(..., true) folds it like
-- X-MSFBL above. Native generation is disabled in payload_transformer.lua
-- (TRACE_HEADERS_CONFIG.supplemental_header = false) while this is in use.
--
-- Payload mirrors kumod's own TraceHeaders::apply_supplemental (see
-- crates/kumod/src/smtp_server.rs in the kumomta source): a "_@_" marker
-- key, then "recipient" (a single email string, or an array of email
-- strings if the message has multiple recipients -- msg:recipient() already
-- returns one vs. the other the same way kumod's recipient_list_string()
-- does), then one key per name in payload_transformer.lua's
-- TRACE_HEADERS_CONFIG.include_meta_names (just "encrypt" here).
local function get_kumofbl_value(msg, metadata)
  local rcpt = msg:recipient()
  local recipient
  if type(rcpt) == 'table' and rcpt[1] then
    recipient = {}
    for i, addr in ipairs(rcpt) do
      recipient[i] = addr.email or tostring(addr)
    end
  else
    recipient = (rcpt and (rcpt.email or tostring(rcpt))) or ''
  end
  local encrypt = (metadata and metadata.encrypt) or ''
  local payload = { ['_@_'] = '\\_/', recipient = recipient, encrypt = encrypt }

  local ok, json_str = pcall(kumo.serde.json_encode, payload)
  if not ok or not json_str then
    kumo.log_error('Failed to encode X-KumoFbl payload into JSON: ' .. tostring(json_str))
    return nil
  end

  local ok2, b64 = pcall(kumo.encode.base64_encode, json_str)
  if not ok2 then
    kumo.log_error('Failed to encode X-KumoFbl payload into base64: ' .. tostring(b64))
    return nil
  end

  return b64
end

-- Undo kumod's RFC 5322 folding on the Subject.
-- kumod's builder (http_message_generated path) folds any Subject longer than
-- ~75 chars with CRLF+WSP. That fold is legal FWS, but Outlook does not unfold
-- it in the subject field and renders two lines (Gmail unfolds correctly). We
-- re-emit the Subject as a single physical line. This runs before
-- dkim.try_sign in init.lua's http_message_generated hook, so the signature
-- (h= includes 'subject') covers the unfolded value.
local function unfold_subject(msg)
  local subject = msg:get_first_named_header_value('Subject')
  if not subject then
    return
  end
  -- Only touch plain-ASCII subjects. Non-ASCII subjects go out as RFC 2047
  -- encoded-words, which Outlook unfolds fine and which we must not re-encode.
  if subject:find('[^\x20-\x7E]') then
    return
  end
  -- get_first_named_header_value returns the unfolded logical value. Drop the
  -- folded copy and re-add on one line. prepend_header with encode omitted
  -- (defaults to false) writes the value verbatim with no folding, and a
  -- Subject never approaches the 998-byte hard limit, so this is safe.
  msg:remove_all_named_headers('Subject')
  msg:prepend_header('Subject', subject)
end

local function parse_headers(msg)
  -- Import custom headers into message metadata for logging/processing.
  -- This will ensure that custom metadata is logged in eventlog
  msg:import_headers {
    { name = 'x-affinity-id' },
    { name = 'x-execution-mode' },
    { name = 'x-ess-validity' },
    { name = 'Subject', match = 'first' }
  }

  -- Set tenant based on affinity headers
  -- Equivalent to set_binding.lua from Momentum
  local hdr_affinity = msg:get_meta("x_affinity_id")
  local hdr_execution_mode = msg:get_meta("x_execution_mode")

  if hdr_affinity and hdr_execution_mode then
    local binding_grp = "affinity_" .. hdr_affinity .. "_" .. hdr_execution_mode
    msg:set_meta('tenant', binding_grp)
  else
    kumo.log_error("No affinity or execution mode found for recipient, using default tenant: " .. tostring(msg:id()))
    msg:set_meta('tenant', 'default')
  end

  -- Handle message expiration (from retry.lua)
  -- x-ess-validity contains Unix timestamp of expiration
  local message_validity_duration = msg:get_meta('x_ess_validity')
  if message_validity_duration then
    local expiration_time = tonumber(message_validity_duration)
    if expiration_time then
      -- Set the per-message expiry. The message expires before being requeued
      local expiration_time_rfc3339 = kumo.time.from_unix_timestamp(expiration_time).rfc3339
      msg:set_scheduling({ expires = expiration_time_rfc3339 })
      msg:set_meta('expire_time', expiration_time_rfc3339)
    else
      kumo.log_error("Invalid x-ess-validity header found for recipient: " .. tostring(msg:id()))
    end
  end

  -- Per-recipient HTTP inject metadata (Kumo stores recipients[].metadata as extra).
  local metadata = msg:get_meta('extra')
  if metadata then
    -- Extract and set encrypt field if present
    if metadata.encrypt then
      msg:set_meta('encrypt', metadata.encrypt)
    else
      kumo.log_error("No encrypt metadata field found for recipient" .. tostring(msg:id()))
    end

    -- Add X-MSFBL header
    local msfbl_value = get_msfbl_value(msg, metadata)
    if msfbl_value then
      msg:append_header('X-MSFBL', msfbl_value, true)
    else
      kumo.log_error('Failed to build X-MSFBL value from msg/metadata: ' .. tostring(msg:id()))
    end

    -- Add X-KumoFbl header (manual, folded -- see get_kumofbl_value comment)
    local kumofbl_value = get_kumofbl_value(msg, metadata)
    if kumofbl_value then
      msg:append_header('X-KumoFbl', kumofbl_value, true)
    else
      kumo.log_error('Failed to build X-KumoFbl value from msg/metadata: ' .. tostring(msg:id()))
    end
  end

  local subject = msg:get_meta('subject')
  if subject ~= nil or metadata then
    metadata = metadata or {}
    metadata.subject = subject
    msg:set_meta('extra', metadata)
  end
end

local mod = {}

function mod.handle_message(msg)
  unfold_subject(msg)
  parse_headers(msg)
end

return mod
