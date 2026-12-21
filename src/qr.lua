local Tables = dofile('src/qr/tables.lua')
local Encode = dofile('src/qr/encode.lua')
local Matrix = dofile('src/qr/matrix.lua')

local QR = {}

QR.MAX_VERSION = Tables.MAX_VERSION
QR.ECC = 'L'

function QR.encode(text)
  if type(text) ~= 'string' or text == '' then
    return nil, 'empty'
  end
  local version = Encode.version_for(text)
  if not version then
    return nil, 'too_long'
  end
  local codewords = Encode.codewords(text, version)
  local out = Matrix.build(version, codewords)
  out.ecc = QR.ECC
  return out
end

return QR
