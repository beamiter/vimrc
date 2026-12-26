vim9script

# All offsets are zero-based byte offsets. Never feed a source expression
# back to Vim for evaluation, even for a CSS function.
# Vim's NFA expands the bounded CSS argument match on every search. The
# backtracking engine handles these short, non-nested branches directly.
const TOKEN = '\%#=1\c\%([[:alnum:]_#]\)\@<!\%(#\x\{3,8}\|0x\x\{6,8}\|\%(rgba\?\|hsla\?\)([^()]\{1,100})\)\%([[:alnum:]_]\)\@!'
const DECIMAL = '^[-+]\?\%(\d\+\%(\.\d\+\)\?\|\.\d\+\)'
const UNITS = {deg: 1.0, grad: 0.9, turn: 360.0, rad: 180.0 / 3.141592653589793}

export def Hex(rgb: list<number>): string
  return printf('#%02x%02x%02x', rgb[0], rgb[1], rgb[2])
enddef

def Unhex(text: string): list<number>
  return mapnew([0, 2, 4, 6], (_, i) => str2nr(strpart(text, i, 2), 16))
enddef

export def Background(): list<number>
  var bg = synIDattr(synIDtrans(hlID('Normal')), 'bg#', 'gui')
  if bg !~# '^#\x\{6}$'
    bg = &background ==# 'light' ? '#ffffff' : '#20242c'
  endif
  return Unhex(bg[1 :] .. 'ff')
enddef

export def Blend(rgba: list<number>, bg: list<number>): list<number>
  var a = rgba[3]
  return mapnew([0, 1, 2], (_, i) => (rgba[i] * a + bg[i] * (255 - a) + 127) / 255)
enddef

# WCAG relative luminance is computed on the composited sRGB color.
export def Luminance(rgb: list<number>): float
  var lum = 0.0
  for [i, weight] in items([0.2126, 0.7152, 0.0722])
    var c = rgb[i] / 255.0
    lum += weight * (c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4))
  endfor
  return lum
enddef

# Blend alpha over the intended surface before comparing the two colors.
export def Contrast(rgb: list<number>, bg: list<number>): float
  var a = Luminance(rgb) + 0.05
  var b = Luminance(bg) + 0.05
  return a > b ? a / b : b / a
enddef

def FromHsl(hue: float, s: float, l: float): list<number>
  var h = fmod(hue, 360.0)
  if h < 0
    h += 360
  endif
  var a = s * (l < 0.5 ? l : 1.0 - l)
  var rgb: list<number> = []
  for n in [0, 8, 4]
    var k = fmod(n + h / 30.0, 12.0)
    var wave = k < 4 ? k - 3 : k < 8 ? 1.0 : k < 10 ? 9 - k : -1.0
    add(rgb, float2nr(round(255 * (l - a * (wave < -1 ? -1.0 : wave)))))
  endfor
  return rgb
enddef

def FunctionColor(text: string): list<number>
  var hsl = text[0] ==# 'h'
  var body = trim(strpart(text, stridx(text, '(') + 1)[: -2])
  var fields: list<string>
  if stridx(body, ',') >= 0
    fields = mapnew(split(body, ',', true), (_, f) => trim(f))
  else
    var sides = split(body, '/', true)
    fields = split(sides[0])
    if len(fields) != 3 || len(sides) > 2
      return []
    endif
    if len(sides) == 2
      add(fields, trim(sides[1]))
    endif
  endif
  if len(fields) < 3 || len(fields) > 4
    return []
  endif
  var values: list<float> = []
  for [i, f] in items(fields)
    var number = matchstr(f, DECIMAL)
    var unit = strpart(f, strlen(number))
    if empty(number)
      return []
    endif
    var value = str2float(number)
    if hsl && i == 0
      if !empty(unit) && !has_key(UNITS, unit)
        return []
      endif
      value *= get(UNITS, unit, 1.0)
    else
      if unit ==# '%'
        value /= 100.0
      elseif !empty(unit) || (hsl && i < 3)
        return []
      elseif i < 3
        value /= 255.0
      endif
      if value < 0 || value > 1
        return []
      endif
    endif
    add(values, value)
  endfor
  var rgb = hsl ? FromHsl(values[0], values[1], values[2])
    : mapnew([0, 1, 2], (_, i) => float2nr(round(values[i] * 255)))
  return add(rgb, float2nr(round(get(values, 3, 1.0) * 255)))
enddef

export def Order(): string
  return get(g:, 'jvide_color_0x_order', 'argb') ==? 'rgba' ? 'rgba' : 'argb'
enddef

export def MayContain(text: string): bool
  return text =~? '#\x\|0x\x\|rgba\?(\|hsla\?('
enddef

export def Scan(text: string, order: string = Order(), limit: number = 8192): list<dict<any>>
  var found: list<dict<any>> = []
  if !MayContain(text)
    return found
  endif
  var offset = 0
  while offset < strlen(text) && len(found) < limit
    var [token, start, stop] = matchstrpos(text, TOKEN, offset)
    if start < 0
      break
    endif
    offset = stop
    var kind = tolower(token[0 : 2])
    var rgba: list<number>
    if kind ==# 'rgb' || kind ==# 'hsl'
      rgba = FunctionColor(tolower(token))
      if empty(rgba)
        continue
      endif
    else
      kind = token[0] ==# '#' ? '#' : '0x'
      var hex = strpart(token, strlen(kind))
      if strlen(hex) <= 4
        hex = substitute(hex, '.', '&&', 'g')
      endif
      if strlen(hex) == 6
        hex ..= 'ff'
      elseif strlen(hex) != 8
        continue
      elseif kind ==# '0x' && order ==# 'argb'
        hex = hex[2 :] .. hex[0 : 1]
      endif
      rgba = Unhex(hex)
    endif
    add(found, {start: start, end: stop, text: token, kind: kind, rgba: rgba})
  endwhile
  return found
enddef

def Decimal(value: float): string
  return substitute(printf('%.3f', value), '\.\?0\+$', '', '')
enddef

def ToHsl(rgba: list<number>): string
  var rgb = rgba[0 : 2]
  var hi = max(rgb)
  var lo = min(rgb)
  var diff = hi - lo
  var light = (hi + lo) / 510.0
  var s = diff == 0 ? 0.0 : diff / (255.0 - abs(hi + lo - 255))
  var h = 0.0
  if diff != 0
    var i = index(rgb, hi)
    h = 120.0 * i + 60.0 * (rgb[(i + 1) % 3] - rgb[(i + 2) % 3]) / diff
    if h < 0
      h += 360
    endif
  endif
  return printf('%s, %s%%, %s%%', Decimal(h), Decimal(100 * s), Decimal(100 * light))
enddef

export def Format(rgba: list<number>, kind: string, original: string = '', order: string = Order()): string
  var alpha = rgba[3] != 255
  if kind ==# '#' || kind ==# '0x'
    var digits = strpart(original, strlen(kind))
    var hex = Hex(rgba)[1 :]
    if alpha || index([4, 8], strlen(digits)) >= 0
      var a = printf('%02x', rgba[3])
      hex = kind ==# '0x' && order ==# 'argb' ? a .. hex : hex .. a
    endif
    if kind ==# '#' && strlen(digits) <= 4 && !empty(digits) && hex =~# '^\%(\(\x\)\1\)\+$'
      hex = substitute(hex, '\(.\).', '\1', 'g')
    endif
    if digits =~# '[A-F]' && digits !~# '[a-f]'
      hex = toupper(hex)
    endif
    return (original =~# '^0X' ? '0X' : kind) .. hex
  endif
  var body = kind ==# 'hsl' ? ToHsl(rgba) : printf('%d, %d, %d', rgba[0], rgba[1], rgba[2])
  var modern = !empty(original) && stridx(original, ',') < 0
  if modern
    body = substitute(body, ',', '', 'g')
  endif
  var four = alpha || original =~? 'a(\|/' || count(original, ',') == 3
  var name = kind .. (four && !modern ? 'a' : '')
  return name .. '(' .. body .. (four ? (modern ? ' / ' : ', ') .. Decimal(rgba[3] / 255.0) : '') .. ')'
enddef
