local kumo = require 'kumo'
local assets = assert(INJECTION_BENCH_ASSETS)
local processor = dofile(assets .. '/message_processor.lua')
local dkim = dofile(assets .. '/dkim.lua')

kumo.on('pre_init', function()
  if INJECTION_BENCH_HTTPINJECT_THREADS > 0 then
    kumo.set_httpinject_threads(INJECTION_BENCH_HTTPINJECT_THREADS)
  end
  if INJECTION_BENCH_SIGNING_THREADS > 0 then
    kumo.dkim.set_signing_threads(INJECTION_BENCH_SIGNING_THREADS)
  end
end)

local function sign(msg)
  local signed, err = dkim.try_sign(msg)
  assert(signed, tostring(err))
  assert(msg:get_first_named_header_value('DKIM-Signature'))
end

kumo.on('http_message_generated', function(msg)
  processor.handle_message(msg)
  sign(msg)
  msg:set_meta('queue', 'null')
end)

kumo.on('benchmark_headers', function(msg)
  processor.handle_message(msg)
  msg:set_meta('queue', 'null')
end)

kumo.on('benchmark_signing', function(msg)
  sign(msg)
  msg:set_meta('queue', 'null')
end)
