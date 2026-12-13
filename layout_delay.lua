-- layout_delay
-- Version: 0.1
--
-- Etale un delai sur la selection selon la position des fixtures dans un layout.
-- Les positions sont normalisees de 0 a 1 en x (gauche -> droite) et en y
-- (haut -> bas), puis chaque axe passe par une fonction de distribution :
--
--   delai = delai_x * fx(x) + delai_y * fy(y)
--
-- Fonctions : const (0 partout), rampe (0 -> 1), inverse (1 -> 0),
--             centre (part du centre vers les bords), bords (des bords vers le centre)
--
-- Le delai est pose sur les valeurs actives du programmeur (Fixture N At Delay X),
-- puis la selection d'origine est restauree.
--
-- Usage :
--   Plugin layout_delay                       -> questions
--   Plugin layout_delay "1 rampe 2 const"     -> layout 1, x en rampe sur 2 s, y constant
--   Plugin layout_delay "1 const centre 1.5"  -> layout 1, y du centre vers les bords sur 1.5 s

local TMP = "layout_delay_tmp"

local function msg(text)
    gma.feedback("layout_delay : " .. text)
    gma.echo("layout_delay : " .. text)
end

local FUNCTIONS = {
    const   = function(u) return 0 end,
    rampe   = function(u) return u end,
    inverse = function(u) return 1 - u end,
    centre  = function(u) return math.abs(2 * u - 1) end,
    bords   = function(u) return 1 - math.abs(2 * u - 1) end,
}
local ALIASES = { c = "const", r = "rampe", i = "inverse", ce = "centre", b = "bords" }
local FN_LIST = "const, rampe, inverse, centre, bords"

local function split(text)
    local out = {}
    for word in text:gmatch("%S+") do out[#out + 1] = word end
    return out
end

local function export_file(cmd)
    local path = gma.show.getvar("PATH") .. "/importexport/" .. TMP .. ".xml"
    gma.cmd(cmd .. ' "' .. TMP .. '" /overwrite')
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    os.remove(path)
    return text
end

-- Cle unique d'une subfixture : "F12", "F12.2" ou "C5" (channel)
local function subfix_key(attrs)
    local fix = attrs:match('fix_id="(%d+)"')
    local cha = attrs:match('cha_id="(%d+)"')
    local sub = attrs:match('sub_index="(%d+)"')
    local key, cmd
    if fix then
        key, cmd = "F" .. fix, "Fixture " .. fix
    elseif cha then
        key, cmd = "C" .. cha, "Channel " .. cha
    else
        return nil
    end
    if sub then
        key, cmd = key .. "." .. sub, cmd .. "." .. sub
    end
    return key, cmd
end

local function free_group()
    for n = 9999, 9000, -1 do
        if not gma.show.getobj.handle("Group " .. n) then return n end
    end
end

-- Selection courante, dans l'ordre, via un groupe temporaire exporte
local function read_selection(group)
    gma.cmd("Store Group " .. group .. " /o /nc")
    local xml = export_file("Export Group " .. group)
    local sel = {}
    if xml then
        for attrs in xml:gmatch("<Subfixture ([^>]-)/>") do
            local key, cmd = subfix_key(attrs)
            if key then sel[#sel + 1] = { key = key, cmd = cmd } end
        end
    end
    return sel
end

-- Positions de toutes les subfixtures du layout : key -> {x, y}
local function read_layout(layout)
    local xml = export_file("Export Layout " .. layout)
    if not xml then return nil end
    local pos = {}
    for attrs, inner in xml:gmatch("<LayoutSubFix ([^>]-)>(.-)</LayoutSubFix>") do
        local sf = inner:match("<Subfixture ([^>]-)/>")
        local key = sf and subfix_key(sf)
        if key and not pos[key] then
            pos[key] = {
                x = tonumber(attrs:match('center_x="([%-%d%.]+)"')) or 0,
                y = tonumber(attrs:match('center_y="([%-%d%.]+)"')) or 0,
            }
        end
    end
    return pos
end

-- "rampe 2" -> {fn, delai}. Retourne nil + erreur si invalide.
local function parse_axis(words, i, axis)
    local name = words[i] and words[i]:lower()
    if not name then return nil, axis .. " : fonction manquante" end
    name = ALIASES[name] or name
    local fn = FUNCTIONS[name]
    if not fn then return nil, axis .. " : " .. words[i] .. " inconnue" end
    local delay = tonumber(words[i + 1] or "")
    if delay then
        if delay < 0 then return nil, axis .. " : delai negatif" end
        return { fn = fn, name = name, delay = delay }, i + 2
    end
    if name ~= "const" then return nil, axis .. " : delai manquant" end
    return { fn = fn, name = name, delay = 0 }, i + 1
end

local function fmt(t)
    local s = string.format("%.2f", t):gsub("0+$", ""):gsub("%.$", "")
    return s
end

local function normalize(value, min, max)
    if max - min < 1e-6 then return 0 end
    return (value - min) / (max - min)
end

local function apply(layout, ax, ay)
    if not gma.show.getobj.handle("Layout " .. layout) then
        return "layout " .. layout .. " introuvable"
    end
    local group = free_group()
    if not group then return "aucun groupe libre (9000-9999)" end

    local sel = read_selection(group)
    if #sel == 0 then
        gma.cmd("Delete Group " .. group .. " /nc")
        return "aucune selection"
    end

    local pos = read_layout(layout)
    local missing = {}
    local minx, maxx, miny, maxy = math.huge, -math.huge, math.huge, -math.huge
    for _, s in ipairs(sel) do
        local p = pos and pos[s.key]
        if p then
            s.x, s.y = p.x, p.y
            minx, maxx = math.min(minx, p.x), math.max(maxx, p.x)
            miny, maxy = math.min(miny, p.y), math.max(maxy, p.y)
        else
            missing[#missing + 1] = s.cmd
        end
    end
    if #missing > 0 then
        gma.cmd("Delete Group " .. group .. " /nc")
        local list = table.concat(missing, ", ", 1, math.min(#missing, 3))
        if #missing > 3 then list = list .. "..." end
        return #missing .. " absente(s) du layout " .. layout .. " : " .. list
    end

    -- Regroupe les fixtures qui ont le meme delai : une commande par valeur
    local by_delay, order = {}, {}
    for _, s in ipairs(sel) do
        local u = normalize(s.x, minx, maxx)
        local v = normalize(s.y, miny, maxy)
        local d = fmt(ax.delay * ax.fn(u) + ay.delay * ay.fn(v))
        if not by_delay[d] then
            by_delay[d] = {}
            order[#order + 1] = d
        end
        table.insert(by_delay[d], s.cmd)
    end
    for _, d in ipairs(order) do
        gma.cmd(table.concat(by_delay[d], " + ") .. " At Delay " .. d)
    end

    -- Restaure la selection d'origine
    gma.cmd("ClearSelection")
    gma.cmd("Group " .. group)
    gma.cmd("Delete Group " .. group .. " /nc")

    msg(string.format("%d fixtures, layout %s, x %s %s s, y %s %s s, %d valeurs de delai",
        #sel, layout, ax.name, fmt(ax.delay), ay.name, fmt(ay.delay), #order))
end

-- "1 rampe 2 const" -> layout, ax, ay
local function parse_all(text)
    local words = split(text)
    local layout = tonumber(words[1] or "")
    if not layout then return nil, "numero de layout manquant" end
    local ax, i = parse_axis(words, 2, "x")
    if not ax then return nil, i end
    local ay, j = parse_axis(words, i, "y")
    if not ay then return nil, j end
    if words[j] then return nil, "en trop : " .. words[j] end
    return { layout = layout, ax = ax, ay = ay }
end

return function(arg)
    if arg and arg ~= "" then
        local p, err = parse_all(arg)
        if p then err = apply(p.layout, p.ax, p.ay) end
        if err then msg("Rien applique : " .. err) end
        return
    end

    local title = "Layout, x, y (ex: 1 rampe 2 const) " .. FN_LIST
    local input = "1 rampe 2 const"
    while true do
        input = gma.textinput(title, input)
        if not input or input == "" then msg("Annule"); return end
        local p, err = parse_all(input)
        if p then err = apply(p.layout, p.ax, p.ay) end
        if not err then
            gma.gui.msgbox("layout_delay", "Delai applique : " .. input)
            return
        end
        msg("Rien applique : " .. err)
        title = err .. " / ex: 1 rampe 2 const"
    end
end
