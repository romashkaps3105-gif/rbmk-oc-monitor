-- rbmk_auto.lua
-- Мониторинг и автоматика РБМК (Hbm's Nuclear Tech Mod) через OpenComputers
-- Установка: wget "https://raw.githubusercontent.com/romashkaps3105-gif/rbmk-oc-monitor/main/rbmk_auto.lua" "/rbmk_auto.lua" -f
-- Запуск:    rbmk_auto

local component = require("component")
local computer  = require("computer")
local event     = require("event")

local gpu = component.gpu
local W, H = gpu.getResolution()

-- ===== настройки =====
local HEAT_WARN   = 700    -- тревога по топливу, °C
local HEAT_SCRAM  = 850    -- аварийный сброс стержней
local STEAM_MIN   = 20     -- % пара в котле, ниже — тревога
local CRYO_MIN    = 15     -- % криогеля в охладителе, ниже — тревога
local AUTO_SCRAM  = true   -- автоматически опускать стержни при перегреве

local function sc(fn, ...)
  if type(fn) ~= "function" then return nil end
  local ok, res = pcall(fn, ...)
  if ok then return res end
  return nil
end

local function fmt(n, d)
  if type(n) ~= "number" then return "?" end
  return string.format("%." .. (d or 0) .. "f", n)
end

local function pct(v, m)
  if type(v) ~= "number" or type(m) ~= "number" or m == 0 then return "?" end
  return fmt(v / m * 100, 0) .. "%"
end

local function color(h, warn)
  if type(h) ~= "number" then return 0x888888 end
  if h >= warn then return 0xFF4444 end
  if h >= warn * 0.8 then return 0xFFAA00 end
  return 0x66FF66
end

-- ===== сбор данных =====
local fuel, controls, boilers, coolers = {}, {}, {}, {}

local function scan()
  fuel, controls, boilers, coolers = {}, {}, {}, {}
  for addr in component.list("rbmk_fuel_rod") do
    table.insert(fuel, { addr = addr, p = component.proxy(addr) })
  end
  for addr in component.list("rbmk_control_rod") do
    table.insert(controls, { addr = addr, p = component.proxy(addr) })
  end
  for addr in component.list("rbmk_boiler") do
    table.insert(boilers, { addr = addr, p = component.proxy(addr) })
  end
  for addr in component.list("rbmk_cooler") do
    table.insert(coolers, { addr = addr, p = component.proxy(addr) })
  end
end

-- ===== отрисовка =====
local y = 1
local function line(txt, c)
  if y > H then return end
  gpu.setForeground(c or 0xFFFFFF)
  gpu.set(2, y, txt:sub(1, W - 2))
  y = y + 1
end

local barW = math.max(12, math.min(W - 40, 30))
local function bar(x, yy, frac, c)
  frac = math.max(0, math.min(1, frac))
  gpu.setForeground(c or 0xFFFFFF)
  gpu.set(x, yy, "[" .. string.rep("=", math.floor(frac * barW))
    .. string.rep(" ", barW - math.floor(frac * barW)) .. "]")
end

local running = true
local function onKey(_, _, char)
  if string.char(char):lower() == "q" then running = false end
end
event.listen("key_down", onKey)

-- ===== главный цикл =====
local lastBeep = 0
local alarm = false

while running do
  scan()
  gpu.setBackground(0x0E0E14)
  gpu.fill(1, 1, W, H, " ")
  gpu.setForeground(0xFFFFFF)
  gpu.set(2, 1, "== RBMK MONITOR ==")
  y = 2
  alarm = false

  -- --- топливо ---
  local maxHeat, sumHeat, minDep, maxDep, maxXe = -1, 0, 0, 0, 0
  for _, r in ipairs(fuel) do
    local h = sc(r.p.getHeat) or 0
    maxHeat = math.max(maxHeat, h)
    sumHeat = sumHeat + h
    local d = sc(r.p.getDepletion)
    if type(d) == "number" then
      minDep = (minDep == 0) and d or math.min(minDep, d)
      maxDep = math.max(maxDep, d)
    end
    local xe = sc(r.p.getXenonPoison)
    if type(xe) == "number" then maxXe = math.max(maxXe, xe) end
    if h >= HEAT_WARN then alarm = true end
    if h >= HEAT_SCRAM and AUTO_SCRAM then
      for _, c in ipairs(controls) do sc(c.p.setLevel, 0) end
      alarm = true
    end
  end
  local avg = #fuel > 0 and sumHeat / #fuel or 0
  line(string.format("Стержни: %d | T макс:%s сред:%s °C  Xe:%s  выгорание:%s-%s",
    #fuel, fmt(maxHeat), fmt(avg), fmt(maxXe, 1), fmt(minDep, 2), fmt(maxDep, 2)),
    color(maxHeat, HEAT_WARN))

  -- --- управляющие стержни ---
  for i, c in ipairs(controls) do
    if i <= 6 then
      local lvl = sc(c.p.getLevel) or 0
      local h = sc(c.p.getHeat)
      bar(4, y, lvl / 100, color(h, HEAT_WARN))
      gpu.set(4 + barW + 2, y, string.format("CR%-2d %5.1f%% T:%s",
        i, lvl, fmt(h)))
      y = y + 1
    end
  end
  if #controls > 6 then
    line(string.format("  ...еще %d управляющих стержней", #controls - 6))
  end

  -- --- котлы ---
  for i, b in ipairs(boilers) do
    if i <= 4 then
      local st, smax = sc(b.p.getSteam), sc(b.p.getSteamMax)
      local frac = (type(st) == "number" and type(smax) == "number" and smax > 0)
        and st / smax or 0
      if frac < STEAM_MIN / 100 then alarm = true end
      bar(4, y, frac, frac < STEAM_MIN / 100 and 0xFF4444 or 0xFFFFFF)
      gpu.set(4 + barW + 2, y, string.format("BOIL%-2d пар:%s", i, pct(st, smax)))
      y = y + 1
    end
  end

  -- --- охладители ---
  local minCryo = nil
  for _, c in ipairs(coolers) do
    local cryo, cmax = sc(c.p.getCryo), sc(c.p.getCryoMax)
    if type(cryo) == "number" and type(cmax) == "number" and cmax > 0 then
      local f = cryo / cmax
      minCryo = minCryo and math.min(minCryo, f) or f
      if f < CRYO_MIN / 100 then alarm = true end
    end
  end
  if minCryo then
    bar(4, y, minCryo, minCryo < CRYO_MIN / 100 and 0xFF4444 or 0xFFFFFF)
    gpu.set(4 + barW + 2, y, string.format("КРИОГЕЛЬ мин:%s  (охладителей:%d)",
      fmt(minCryo * 100, 0) .. "%", #coolers))
    y = y + 1
  end

  gpu.setForeground(alarm and 0xFF4444 or 0x66FF66)
  gpu.set(2, H, alarm and "!!! ТРЕВОГА !!!" or "Норма   [Q] выход")

  if alarm and computer.uptime() - lastBeep > 2 then
    lastBeep = computer.uptime()
    computer.beep(880, 0.2)
  end
  event.pull(0.5)
end

event.ignore("key_down", onKey)
gpu.setBackground(0x000000)
gpu.setForeground(0xFFFFFF)
gpu.fill(1, 1, W, H, " ")
print("Монитор остановлен.")
