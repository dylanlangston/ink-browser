local I18N = dofile('src/i18n.lua')

local Theme = {}

local ORDER = { 'auto', 'light', 'dark' }
local KEYS = { auto = 'settings.theme_auto', light = 'settings.theme_light', dark = 'settings.theme_dark' }

function Theme.detect(ctx)
  local ok, display = pcall(function()
    return ctx.device:display()
  end)
  if ok and type(display) == 'table' then
    return display.dark and 'dark' or 'light'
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
