local I18N = dofile('src/i18n.lua')

local Theme = {}

local ORDER = { 'auto', 'light', 'dark' }
local KEYS = { auto = 'settings.theme_auto', light = 'settings.theme_light', dark = 'settings.theme_dark' }

local PROBES = {
  function(ctx)
    return ctx.device:display().dark
  end,
  function(ctx)
    return ctx.screen and ctx.screen.dark
  end,
  function(ctx)
    return ctx.display and ctx.display.dark
  end,
}

function Theme.detect(ctx)
  ctx = ctx or {}
  for _, probe in ipairs(PROBES) do
    local ok, value = pcall(probe, ctx)
    if ok and value ~= nil then
      return value and 'dark' or 'light'
    end
  end
  return 'light'
end

function Theme.resolve(ctx, setting)
  if setting == 'dark' or setting == 'light' then
    return setting
  end
  return Theme.detect(ctx)
end

function Theme.next(current)
  for i, v in ipairs(ORDER) do
    if v == current then
      return ORDER[i % #ORDER + 1]
    end
  end
  return 'auto'
end

function Theme.label(setting, T)
  T = T or I18N.current
  return T(KEYS[setting] or KEYS.auto)
end

return Theme
