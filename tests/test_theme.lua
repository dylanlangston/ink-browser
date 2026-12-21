local I18N = dofile('src/i18n.lua')
local Theme = dofile('src/theme.lua')
local Fixture = dofile('tests/data_fixture.lua')
local ctx = Fixture.ctx()

local device = function(dark)
  return { device = {
    display = function(self)
      return { dark = dark }
    end,
  } }
end

eq(Theme.detect({}), 'light', 'no signal means light')
eq(Theme.detect(device(true)), 'dark', 'device:display().dark')
eq(Theme.detect(device(false)), 'light', 'device:display().dark false')
eq(Theme.detect({ screen = { dark = true } }), 'dark', 'older screen probe works')
eq(Theme.detect({ display = { dark = true } }), 'dark', 'display fallback probe works')

local broken = setmetatable({}, {
  __index = function()
    error('no such member')
  end,
})
eq(Theme.detect({ device = broken }), 'light', 'a probing error is survived')

eq(Theme.resolve(device(true), 'auto'), 'dark', 'auto follows the firmware')
eq(Theme.resolve(device(true), 'light'), 'light', 'an explicit setting wins')
eq(Theme.resolve({}, 'dark'), 'dark', 'dark can be forced')
eq(Theme.resolve({}, 'auto'), 'light', 'auto defaults to light')
eq(Theme.resolve(device(true), 'unknown'), 'dark', 'unknown setting behaves like auto')

eq(Theme.next('auto'), 'light', 'cycle auto')
eq(Theme.next('light'), 'dark', 'cycle light')
eq(Theme.next('dark'), 'auto', 'cycle dark')
eq(Theme.next('unknown'), 'auto', 'unknown setting cycles from auto')

eq(Theme.label('auto'), 'Automatic', 'label auto')
eq(Theme.label('dark'), 'Dark', 'label dark')
local de = I18N.new({ locale = 'de', ctx = ctx })
eq(Theme.label('auto', de), 'Automatisch', 'localized auto label')
eq(Theme.label('light', de), 'Hell', 'localized light label')
eq(Theme.label('dark', de), 'Dunkel', 'localized dark label')
I18N.new({ locale = 'en' })
