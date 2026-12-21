local Fonts = dofile('src/fonts.lua')

local function make_font(name, px, lh, per)
  return {
    name = name,
    px = px,
    line_height = lh,
    measure = function(self, s)
      return #s * (per or 10)
    end,
  }
end

local function base_fonts()
  return {
    small = make_font('small', 17, 20, 8),
    medium = make_font('medium', 20, 24, 10),
    large = make_font('large', 26, 30, 12),
  }
end

local function detailed_fonts()
  local roles = base_fonts()
  local cache = {}
  local calls = {}
  function roles:size(...)
    local n = select('#', ...)
    local px, sample = ...
    calls[#calls + 1] = { px = px, sample = sample, n = n }
    local face, lh, width = 'Latin', px + 4, 10
    local symbol, cjk, arabic = false, false, false
    for _, cp in utf8.codes(sample) do
      if
        (cp >= 0x2190 and cp <= 0x23FF)
        or (cp >= 0x25A0 and cp <= 0x27BF)
        or (cp >= 0x2B00 and cp <= 0x2BFF)
        or (cp >= 0x1F000 and cp <= 0x1FAFF)
      then
        symbol = true
      elseif (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xAC00 and cp <= 0xD7AF) then
        cjk = true
      elseif cp >= 0x0600 and cp <= 0x08FF then
        arabic = true
      end
    end
    if arabic then
      return nil, 'invalid_argument'
    end
    if symbol then
      face, lh, width = 'Symbols', px + 16, 7
    elseif cjk then
      face, lh, width = 'CJK', px + 8, 14
    end
    local key = face .. ':' .. px
    local font = cache[key]
    if not font then
      font = make_font(face, px, lh, width)
      cache[key] = font
    end
    return font
  end
  return roles, calls, cache
end

local plain = base_fonts()
eq(Fonts.resolve(plain, 'medium', 'Hello'), plain.medium, 'plain fonts use base role')
eq(Fonts.space_font(plain, 'small'), plain.small, 'plain space uses base role')

local roles, calls = detailed_fonts()
eq(Fonts.px(roles, 'small'), 17, 'px from base font px')
eq(Fonts.px(roles, 'medium'), 20, 'px from medium font px')
local f = Fonts.resolve(roles, 'medium', 'Hello')
eq(f.name, 'Latin', 'latin sample selects latin face')
eq(f.line_height, 24, 'selected face metrics retained')
eq(calls[#calls].px, 20, 'host size gets role px')
eq(calls[#calls].sample, 'Hello', 'host size gets sample')
eq(calls[#calls].n, 2, 'size receives only px and sample')

local before = #calls
eq(Fonts.resolve(roles, 'medium', 'Hello'), f, 'resolved fonts are cached')
eq(#calls, before, 'cache hit skips host size')

local symbol = Fonts.resolve(roles, 'medium', '❤️')
eq(symbol.name, 'Symbols', 'symbol sample selects symbol face')
eq(calls[#calls].sample, '❤', 'variation selector stripped from sample')
local before_space = #calls
eq(Fonts.resolve(roles, 'medium', '❤'), symbol, 'same sanitized sample reuses cache')
eq(#calls, before_space, 'variation selector hit cached font')
eq(Fonts.resolve(roles, 'small', '❤').name, 'Symbols', 'other role selects its own px')
eq(calls[#calls].px, 17, 'small role sends small px')

local cjk = Fonts.resolve(roles, 'medium', '中文')
eq(cjk.name, 'CJK', 'cjk sample selects cjk face')
eq(calls[#calls].sample, '中文', 'cjk sample preserved')

local arabic_before = #calls
eq(Fonts.resolve(roles, 'medium', 'ب'), roles.medium, 'rejected sample falls back to base role')
eq(calls[#calls].sample, 'ب', 'arabic sample was attempted')
check(#calls > arabic_before, 'arabic attempt called host size')

before = #calls
eq(Fonts.resolve(roles, 'medium', string.char(0xFF)), roles.medium, 'invalid utf8 falls back to base role')
eq(#calls, before, 'invalid utf8 does not call host size')

local long = Fonts.resolve(roles, 'medium', string.rep('a', 300))
eq(long.name, 'Latin', 'long sample still resolves')
eq(#calls[#calls].sample, 256, 'sample clamped to 256 bytes')
check(utf8.len(calls[#calls].sample) == 256, 'truncated sample is valid utf8')

eq(Fonts.space_font(roles, 'small').name, 'Latin', 'space uses latin sample')
eq(calls[#calls].sample, 'A', 'space selection samples a latin glyph')
eq(calls[#calls].px, 17, 'space uses role px')

local clamped = base_fonts()
local clamp_calls = {}
local host = {
  size = function(_, px, sample)
    clamp_calls[#clamp_calls + 1] = { px = px, sample = sample }
    return make_font('Clamped', px, px + 2, 9)
  end,
}
Fonts.bind(clamped, host, { small = 2, medium = 120, large = 24 })
eq(Fonts.px(clamped, 'small'), 8, 'px lower bound clamped to 8')
eq(Fonts.px(clamped, 'medium'), 96, 'px upper bound clamped to 96')
eq(Fonts.px(clamped, 'large'), 24, 'px inside range preserved')
eq(Fonts.resolve(clamped, 'small', 'x').px, 8, 'host called with clamped lower px')
eq(Fonts.resolve(clamped, 'medium', 'x').px, 96, 'host called with clamped upper px')
eq(clamp_calls[1].px, 8, 'lower clamp passed to host')
eq(clamp_calls[2].px, 96, 'upper clamp passed to host')

local broken = base_fonts()
local throwing = {
  size = function()
    error('boom')
  end,
}
Fonts.bind(broken, throwing, { small = 17, medium = 20, large = 26 })
eq(Fonts.resolve(broken, 'medium', 'Hi'), broken.medium, 'host errors fall back to base role')

local string_host = base_fonts()
local returns_string = {
  size = function()
    return 'not a font'
  end,
}
Fonts.bind(string_host, returns_string, { small = 17, medium = 20, large = 26 })
eq(Fonts.resolve(string_host, 'medium', 'Hi'), string_host.medium, 'non-font result falls back')

local runs = Fonts.runs(roles, 'medium', 'Hello中文😀🖂end')
eq(#runs, 5, 'mixed script text splits into fallback runs')
eq(runs[1].text, 'Hello', 'latin run text')
eq(runs[1].font.name, 'Latin', 'latin run font')
eq(runs[2].text, '中文', 'cjk run text')
eq(runs[2].font.name, 'CJK', 'cjk run font')
eq(runs[3].text, '😀', 'emoji run text')
eq(runs[3].font.name, 'Symbols', 'emoji run font')
eq(runs[4].text, '🖂', 'second symbol cluster is separate')
eq(runs[4].font.name, 'Symbols', 'second symbol run font')
eq(runs[5].text, 'end', 'trailing latin run text')
eq(runs[5].font.name, 'Latin', 'trailing latin font')

local heart_runs = Fonts.runs(roles, 'medium', '❤️')
eq(#heart_runs, 1, 'variation selector stays with cluster')
eq(heart_runs[1].text, '❤️', 'variation selector preserved in run text')
eq(heart_runs[1].font.name, 'Symbols', 'heart cluster uses symbol font')

local zwj = utf8.char(0x200D)
local family_text = '👨' .. zwj .. '👩' .. zwj .. '👧'
local family = Fonts.runs(roles, 'medium', family_text)
eq(#family, 1, 'zwj sequence stays one run')
eq(family[1].text, family_text, 'zwj sequence text preserved')
eq(family[1].font.name, 'Symbols', 'zwj sequence uses symbol font')

local combining_text = 'e' .. utf8.char(0x0301)
local combining = Fonts.runs(roles, 'medium', combining_text)
eq(#combining, 1, 'combining mark stays with base character')
eq(combining[1].text, combining_text, 'combining mark text preserved')
eq(combining[1].font.name, 'Latin', 'combining mark keeps latin font')

local long_text = string.rep('a', 300)
local long_runs = Fonts.runs(roles, 'medium', long_text)
eq(#long_runs, 2, 'long run chunks at sample limit')
eq(#long_runs[1].text, 256, 'first chunk is 256 bytes')
eq(#long_runs[2].text, 44, 'second chunk carries remainder')
eq(long_runs[1].text .. long_runs[2].text, long_text, 'chunking preserves text')

local invalid_runs = Fonts.runs(roles, 'medium', string.char(0xFF))
eq(#invalid_runs, 1, 'invalid utf8 stays one run')
eq(invalid_runs[1].text, string.char(0xFF), 'invalid utf8 text preserved')
eq(invalid_runs[1].font, roles.medium, 'invalid utf8 uses base font')

local arabic_runs = Fonts.runs(roles, 'medium', 'ب')
eq(#arabic_runs, 1, 'arabic stays one run')
eq(arabic_runs[1].text, 'ب', 'arabic text preserved')
eq(arabic_runs[1].font, roles.medium, 'arabic run falls back to base font')

eq(#Fonts.runs(roles, 'medium', ''), 0, 'empty text has no runs')

local flag_runs = Fonts.runs(roles, 'medium', '🇺🇸')
eq(#flag_runs, 1, 'regional indicator pair stays one run')
eq(flag_runs[1].text, '🇺🇸', 'flag text preserved')
eq(flag_runs[1].font.name, 'Symbols', 'flag uses symbol coverage font')

local fresh_roles = base_fonts()
local fresh_calls, fresh_made = 0, 0
local fresh_host = {
  size = function(_, px)
    fresh_calls = fresh_calls + 1
    fresh_made = fresh_made + 1
    return make_font('Custom', px, px + 4, 10)
  end,
}
Fonts.bind(fresh_roles, fresh_host, { small = 17, medium = 20, large = 26 })
local fresh_a = Fonts.resolve(fresh_roles, 'medium', 'Hello')
local fresh_b = Fonts.resolve(fresh_roles, 'medium', 'World')
eq(fresh_a, fresh_b, 'equivalent host faces share one canonical object')
eq(fresh_made, 2, 'distinct samples each queried the host once')
local calls_before_repeat = fresh_calls
eq(Fonts.resolve(fresh_roles, 'medium', 'Hello'), fresh_a, 'sample cache hits return canonical face')
eq(fresh_calls, calls_before_repeat, 'sample cache hit avoids host call')
local stable = true
for i = 1, 80 do
  if Fonts.resolve(fresh_roles, 'medium', 'sample' .. i) ~= fresh_a then
    stable = false
  end
end
check(stable, 'canonical face survives sample cache resets')
eq(fresh_calls, calls_before_repeat + 80, 'each distinct sample queries the host once')
local calls_before_clear = fresh_calls

Fonts.clear()
local after_clear = Fonts.runs(roles, 'medium', 'Latin')
eq(#after_clear, 1, 'font resolution still works after cache clear')
eq(after_clear[1].font.name, 'Latin', 'cleared cache resolves the same face')
Fonts.clear()
local after_fresh_clear = Fonts.resolve(fresh_roles, 'medium', 'Hello')
eq(after_fresh_clear.name, 'Custom', 'cache clear rebuilds canonical faces')
eq(fresh_calls, calls_before_clear + 1, 'cache clear drops cached samples')
