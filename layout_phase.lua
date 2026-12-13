-- layout_phase
-- Version: 0.7
--
-- Etale la PHASE d'un effet sur la selection selon la position des fixtures
-- dans un layout (meme moteur que layout_delay). Positions normalisees de 0 a 1
-- en x (gauche -> droite) et en y (haut -> bas), formes par axe, puis mise a
-- l'echelle entre min et max (en degres) :
--
--   phase = min + (max - min) * (fx(x) + fy(y)) / plus grande somme de la selection
--
-- Formes : const ou 0, rampe, inverse, centre, bords (comme layout_delay).
-- Astuce : 0 et 360 donnent la meme phase. Pour une vague sur un cycle complet
-- sans doublon aux extremites, prendre max = 360 * (n - 1) / n (ex: 288 pour 5).
--
-- Types de preset (fin de ligne) : dim pos gobo col beam focus ctrl shap video,
-- ou 1 a 9, ou "tout" pour tous les types.
-- Sans type : en mode programmeur, le type selectionne a la console ($PRESET),
-- comme layout_delay (une passe par type) ; avec E<n>, toutes les lignes de l'effet.
-- La phase n'est posee que sur les attributs qui ont un EFFET actif
-- dans le programmeur (effet du pool : At Effect N), fixture par fixture
-- (Fixture ... puis Attribute "DIM" At EffectPhase X).
-- Les attributs sont lus en stockant le programmeur dans une sequence
-- temporaire, exportee puis annulee par Oops (le programmeur redevient actif).
--
-- "E3" en debut de ligne : ecrit les phases DIRECTEMENT dans l'effet 3 du pool,
-- sans programmeur ni selection. Les fixtures sont celles enregistrees dans
-- l'effet (effet selectif). Le plugin exporte l'effet, remplace les EFFECTDATA
-- (phase par fixture) des lignes concernees, puis reimporte l'effet a sa place.
-- Phase dans le XML : degres / 360 * 2^28 (entier 32 bits signe).
--
-- Layout : le meme layout par defaut que layout_delay (LAYOUTDELAYDEF).
-- "L3" en debut de ligne pour une fois ; "layout" seul l'oublie.
--
-- Usage :
--   Plugin layout_phase                         -> saisie (la derniere est proposee)
--   Plugin layout_phase "0 288 rampe 0"         -> vague gauche -> droite, type selectionne
--   Plugin layout_phase "0 288 rampe 0 tout"    -> tous les effets du programmeur
--   Plugin layout_phase "0 360 centre centre"   -> du centre vers les coins
--   Plugin layout_phase "L3 0 180 0 rampe dim"  -> layout 3, dimmer seulement
--   Plugin layout_phase "E3 0 288 rampe 0"      -> directement dans l'effet 3

local TMP = "layout_phase_tmp"
local LASTVAR = "LAYOUTPHASELAST"
local DEFVAR = "LAYOUTDELAYDEF"

local function msg(text)
    gma.feedback("layout_phase : " .. text)
    gma.echo("layout_phase : " .. text)
end

local FUNCTIONS = {
    const   = function(u) return 0 end,
    rampe   = function(u) return u end,
    inverse = function(u) return 1 - u end,
    centre  = function(u) return math.abs(2 * u - 1) end,
    bords   = function(u) return 1 - math.abs(2 * u - 1) end,
}
local ALIASES = { ["0"] = "const", c = "const", r = "rampe", i = "inverse", ce = "centre", b = "bords" }

-- Types de preset : numero -> nom MA, et les mots acceptes
local PRESET_NAMES = { "DIMMER", "POSITION", "GOBO", "COLOR", "BEAM", "FOCUS", "CONTROL", "SHAPERS", "VIDEO" }
local PRESET_WORDS = {
    dim = 1, dimmer = 1, pos = 2, position = 2, gobo = 3, col = 4, color = 4, couleur = 4,
    beam = 5, focus = 6, ctrl = 7, control = 7, shap = 8, shapers = 8, video = 9,
}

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

local function free_slot(kind)
    for n = 9999, 9000, -1 do
        if not gma.show.getobj.handle(kind .. " " .. n) then return n end
    end
end

-- Attributs du programmeur qui ont un effet : key -> {ATTR = true}.
-- Store dans une sequence temporaire, export, puis Oops : le Store desactive
-- le programmeur, le Oops le restaure tel quel.
local function read_active()
    local seq = free_slot("Sequence")
    if not seq then return nil, "aucune sequence libre (9000-9999)" end
    gma.cmd("Store Sequence " .. seq .. " Cue 1 /o /nc")
    if not gma.show.getobj.handle("Sequence " .. seq) then
        return nil, "aucune valeur active dans le programmeur"
    end
    local xml = export_file("Export Sequence " .. seq)
    gma.cmd("Oops /nc")
    if gma.show.getobj.handle("Sequence " .. seq) then
        gma.cmd("Delete Sequence " .. seq .. " /nc")
    end
    local active = {}
    for block in (xml or ""):gmatch("<CueData [^>]*>(.-)</CueData>") do
        local effect = block:match('<Effect name="[^"]*">(.-)</Effect>')
        local number = effect and tonumber(effect:match(".*<No>(%d+)</No>"))
        local attrs = effect and block:match("<Channel ([^>]-)/>") or ""
        local fix = attrs:match('fixture_id="(%d+)"')
        local cha = attrs:match('channel_id="(%d+)"')
        -- Sous-fixture : subfixture_id dans un cue (absent pour la sous-fixture 1)
        local sub = attrs:match('subfixture_id="(%d+)"') or attrs:match('sub_index="(%d+)"')
        local attr = attrs:match('attribute_name="([^"]+)"')
        local key = fix and ("F" .. fix) or (cha and ("C" .. cha))
        if key and attr then
            if sub then key = key .. "." .. sub end
            active[key] = active[key] or {}
            active[key][attr:upper()] = number or 0
        end
    end
    return active
end

-- Noms des attributs des types de preset : {DIM = true, DIMMERCURVE = true, ...}
local function type_attributes(types)
    local O = gma.show.getobj
    local set = {}
    for _, n in ipairs(types) do
        local t = O.handle("PresetType " .. n)
        if t then
            for i = 0, O.amount(t) - 1 do
                local feature = O.child(t, i)
                for j = 0, O.amount(feature) - 1 do
                    local name = O.name(O.child(feature, j)):gsub("%s+%d+$", "")
                    set[name:upper()] = true
                end
            end
        end
    end
    return set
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

local function fmt(t)
    local s = string.format("%.3f", t):gsub("0+$", ""):gsub("%.$", "")
    return s
end

local function normalize(value, min, max)
    if max - min < 1e-6 then return 0 end
    return (value - min) / (max - min)
end

-- "[L2] 0 288 rampe const dim pos" -> {layout (nil = defaut), min, max, fx, fy, types}
local function parse_all(text)
    local w = split(text)
    local p = {}
    while w[1] do
        local kind, n = w[1]:match("^([lLeE])(%d+)$")
        if not kind then break end
        if kind:lower() == "l" then p.layout = tonumber(n) else p.effect = tonumber(n) end
        table.remove(w, 1)
    end
    p.min, p.max = tonumber(w[1] or ""), tonumber(w[2] or "")
    if not p.min then return nil, "phase min manquante" end
    if not p.max then return nil, "phase max manquante" end
    for i, axis in ipairs({ "x", "y" }) do
        local word = w[2 + i]
        if not word then return nil, axis .. " : forme manquante" end
        local name = ALIASES[word:lower()] or word:lower()
        if not FUNCTIONS[name] then return nil, axis .. " : " .. word .. " inconnue" end
        p["f" .. axis], p["n" .. axis] = FUNCTIONS[name], name
    end
    p.types = {}
    for i = 5, #w do
        local word = w[i]:lower()
        if word == "tout" or word == "all" then
            p.all = true
        else
            local n = PRESET_WORDS[word] or tonumber(word)
            if not n or not PRESET_NAMES[n] then return nil, "type " .. w[i] .. " inconnu" end
            p.types[#p.types + 1] = n
        end
    end
    if #p.types == 0 and not p.all and not p.effect then
        -- Type selectionne a la console
        local current = (gma.show.getvar("PRESET") or ""):upper()
        for n, name in ipairs(PRESET_NAMES) do
            if name == current then p.types[1] = n end
        end
        if #p.types == 0 then return nil, "selectionne un type de preset, ou ajoute dim, pos... ou tout" end
        p.current = current
    end
    if #p.types == 0 then
        -- tout, ou effet sans type : seuls les attributs avec un effet seront touches
        for n = 1, #PRESET_NAMES do p.types[n] = n end
        p.all = true
    end
    return p
end

local function effect_file(name)
    return gma.show.getvar("PATH") .. "/effects/" .. name .. ".xml"
end

local function export_effect(n, name)
    gma.cmd("Export Effect " .. n .. ' "' .. name .. '" /overwrite')
    local path = effect_file(name)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    os.remove(path)
    return text
end

-- Decoupe un export d'effet : debut, lignes d'effet, EFFECTDATA, fin
local function parse_effect(xml)
    local first = xml and xml:find("<Effectline ", 1, true)
    local stop = xml and xml:find("</Effect>", 1, true)
    if not first or not stop then return nil end
    local body = xml:sub(first, stop - 1)
    local e = { head = xml:sub(1, first - 1), tail = xml:sub(stop), lines = {}, data = {} }
    for text in body:gmatch("(<Effectline .-</Effectline>)") do
        e.lines[#e.lines + 1] = {
            attr = text:match('attribute="([^"]+)"'),
            index = tonumber(text:match('index="(%d+)"')),
            text = text,
        }
    end
    for text in body:gmatch("(<EFFECTDATA [^>]-/>)") do
        e.data[#e.data + 1] = { line = tonumber(text:match('line="(%d+)"')), text = text }
    end
    return e
end

-- Fixture d'une ligne d'effet : "101:" -> F101, "201.3:" -> F201.3 (sous-fixture),
-- ":5" -> C5 (channel)
local function effect_key(text)
    local fix, cha = text:match("^([%d%.]*):([%d%.]*)$")
    if not fix then return nil end
    if fix ~= "" then return "F" .. fix end
    if cha ~= "" then return "C" .. cha end
end

local function phase_value(deg)
    local v = math.floor(deg / 360 * 268435456 + 0.5) % 4294967296
    return string.format("%.0f", v)
end

-- Ecrit les phases directement dans l'effet p.effect du pool
local function apply_effect(p)
    local O = gma.show.getobj
    if not O.handle("Effect " .. p.effect) then return "Effect " .. p.effect .. " introuvable" end
    if not O.handle("Layout " .. p.layout) then return "layout " .. p.layout .. " introuvable" end
    local e = parse_effect(export_effect(p.effect, TMP))
    if not e then return "export de l'effet " .. p.effect .. " illisible" end

    local allowed = type_attributes(p.types)
    local targets, is_target, fixtures, seen, attrs = {}, {}, {}, {}, {}
    for _, l in ipairs(e.lines) do
        if l.attr and allowed[l.attr:upper()] then
            l.fixtures = {}
            for f in l.text:gmatch("<Fixture>([^<]*)</Fixture>") do
                l.fixtures[#l.fixtures + 1] = f
                if not seen[f] then
                    seen[f] = true
                    fixtures[#fixtures + 1] = f
                end
            end
            targets[#targets + 1] = l
            is_target[l.index] = true
            attrs[#attrs + 1] = l.attr
        end
    end
    if #targets == 0 then return "aucune ligne de ce type dans l'effet " .. p.effect end
    if #fixtures == 0 then return "effet " .. p.effect .. " non selectif (aucune fixture enregistree)" end

    local pos = read_layout(p.layout)
    local missing, q = {}, {}
    local minx, maxx, miny, maxy = math.huge, -math.huge, math.huge, -math.huge
    for _, f in ipairs(fixtures) do
        local key = effect_key(f)
        local xy = key and pos and pos[key]
        if xy then
            q[f] = xy
            minx, maxx = math.min(minx, xy.x), math.max(maxx, xy.x)
            miny, maxy = math.min(miny, xy.y), math.max(maxy, xy.y)
        else
            missing[#missing + 1] = f
        end
    end
    if #missing > 0 then
        local list = table.concat(missing, ", ", 1, math.min(#missing, 3))
        if #missing > 3 then list = list .. "..." end
        return #missing .. " fixture(s) de l'effet absente(s) du layout " .. p.layout .. " : " .. list
    end

    local raw, top = {}, 0
    for _, f in ipairs(fixtures) do
        raw[f] = p.fx(normalize(q[f].x, minx, maxx)) + p.fy(normalize(q[f].y, miny, maxy))
        top = math.max(top, raw[f])
    end

    -- Lignes inchangees, puis EFFECTDATA : on garde ceux des autres lignes
    local out = {}
    for _, l in ipairs(e.lines) do out[#out + 1] = l.text end
    for _, d in ipairs(e.data) do
        if not is_target[d.line] then out[#out + 1] = d.text end
    end
    for _, l in ipairs(targets) do
        for _, f in ipairs(l.fixtures) do
            local ratio = top > 1e-6 and raw[f] / top or 0
            local deg = p.min + (p.max - p.min) * ratio
            out[#out + 1] = string.format('<EFFECTDATA line="%d" fixture="%s" phase="%s" />',
                l.index, f, phase_value(deg))
        end
    end
    local path = effect_file(TMP)
    local f = io.open(path, "w")
    if not f then return "ecriture impossible" end
    f:write(e.head .. table.concat(out, "\n\t\t") .. "\n\t" .. e.tail)
    f:close()
    gma.cmd('Import "' .. TMP .. '" At Effect ' .. p.effect .. " /nc")
    os.remove(path)

    msg(string.format("Effect %d : %d fixtures, layout %d, phase %s thru %s, x %s, y %s (%s)",
        p.effect, #fixtures, p.layout, fmt(p.min), fmt(p.max), p.nx, p.ny, table.concat(attrs, " ")))
end

local function apply(p)
    if p.effect then return apply_effect(p) end
    if not gma.show.getobj.handle("Layout " .. p.layout) then
        return "layout " .. p.layout .. " introuvable"
    end
    local group = free_slot("Group")
    if not group then return "aucun groupe libre (9000-9999)" end

    local sel = read_selection(group)
    if #sel == 0 then
        gma.cmd("Delete Group " .. group .. " /nc")
        return "aucune selection"
    end

    local pos = read_layout(p.layout)
    local missing = {}
    local minx, maxx, miny, maxy = math.huge, -math.huge, math.huge, -math.huge
    for _, s in ipairs(sel) do
        local q = pos and pos[s.key]
        if q then
            s.x, s.y = q.x, q.y
            minx, maxx = math.min(minx, q.x), math.max(maxx, q.x)
            miny, maxy = math.min(miny, q.y), math.max(maxy, q.y)
        else
            missing[#missing + 1] = s.cmd
        end
    end
    if #missing > 0 then
        gma.cmd("Delete Group " .. group .. " /nc")
        local list = table.concat(missing, ", ", 1, math.min(#missing, 3))
        if #missing > 3 then list = list .. "..." end
        return #missing .. " absente(s) du layout " .. p.layout .. " : " .. list
    end

    -- Forme brute puis mise a l'echelle entre min et max
    local top = 0
    for _, s in ipairs(sel) do
        s.raw = p.fx(normalize(s.x, minx, maxx)) + p.fy(normalize(s.y, miny, maxy))
        top = math.max(top, s.raw)
    end

    -- Attributs actifs de la selection, limites aux types demandes
    local active, err = read_active()
    if not active then
        gma.cmd("Delete Group " .. group .. " /nc")
        return err
    end
    local allowed = type_attributes(p.types)

    -- Une commande par attribut et par valeur de phase
    local cmds, attr_order = {}, {}
    for _, s in ipairs(sel) do
        local ratio = top > 1e-6 and s.raw / top or 0
        local d = fmt(p.min + (p.max - p.min) * ratio)
        -- La sous-fixture 1 n'a pas de numero dans un cue : "F201.1" -> "F201"
        local values = active[s.key] or active[(s.key:gsub("%.1$", ""))] or {}
        for attr in pairs(values) do
            if allowed[attr] then
                if not cmds[attr] then
                    cmds[attr] = { list = {}, order = {} }
                    attr_order[#attr_order + 1] = attr
                end
                local c = cmds[attr]
                if not c.list[d] then
                    c.list[d] = {}
                    c.order[#c.order + 1] = d
                end
                table.insert(c.list[d], s.cmd)
            end
        end
    end
    if #attr_order == 0 then
        gma.cmd("Delete Group " .. group .. " /nc")
        if p.all then return "aucun effet actif dans la selection (At Effect N)" end
        if p.current then
            return "aucun effet actif sur " .. p.current .. " : selectionne le type de l'effet, ou ajoute tout"
        end
        return "aucun effet actif de ce type dans la selection (At Effect N)"
    end
    table.sort(attr_order)

    local previous = gma.show.getvar("PRESET")
    for _, attr in ipairs(attr_order) do
        local c = cmds[attr]
        for _, d in ipairs(c.order) do
            -- Selection puis attribut en deux commandes : sur une seule ligne,
            -- MA n'applique la valeur qu'a la premiere fixture de la liste
            gma.cmd("ClearSelection")
            gma.cmd(table.concat(c.list[d], " + "))
            gma.cmd('Attribute "' .. attr .. '" At EffectPhase ' .. d)
        end
    end
    if previous and previous ~= "" then gma.cmd('PresetType "' .. previous .. '"') end

    -- Restaure la selection d'origine
    gma.cmd("ClearSelection")
    gma.cmd("Group " .. group)
    gma.cmd("Delete Group " .. group .. " /nc")

    local names = {}
    for _, n in ipairs(p.types) do names[#names + 1] = PRESET_NAMES[n]:lower() end
    p.summary = string.format("%d fixtures, layout %d, phase %s thru %s, x %s, y %s, %s (%s)",
        #sel, p.layout, fmt(p.min), fmt(p.max), p.nx, p.ny,
        p.all and "tous les effets" or table.concat(names, " "), table.concat(attr_order, " "))
    msg(p.summary)
end

local function default_layout()
    local value = gma.user.getvar(DEFVAR)
    return value and tonumber(value)
end

local function forget_default()
    gma.user.setvar(DEFVAR, nil)
    msg("layout par defaut oublie")
end

-- Demande un layout existant, puis propose de le garder par defaut
local function ask_layout()
    local title = "Numero du layout"
    local input = ""
    while true do
        input = gma.textinput(title, input)
        if not input or input == "" then return nil end
        local n = tonumber((input:gsub("^%s*[lL]?", ""):gsub("%s+$", "")))
        if n and gma.show.getobj.handle("Layout " .. n) then
            if gma.gui.confirm("layout_phase", "Toujours utiliser le layout " .. n .. " par defaut ?") then
                gma.user.setvar(DEFVAR, tostring(n))
                msg("layout " .. n .. " par defaut")
            end
            return n
        end
        title = (n and ("layout " .. n .. " introuvable") or "numero invalide") .. " / numero du layout"
    end
end

return function(arg)
    if arg and arg ~= "" then
        if arg:lower():match("^%s*layout%s*$") then forget_default(); return end
        local p, err = parse_all(arg)
        if p then
            p.layout = p.layout or default_layout()
            if not p.layout then
                err = "aucun layout par defaut : ajoute L<numero> en debut de ligne"
            else
                err = apply(p)
            end
        end
        if err then msg("Rien applique : " .. err) end
        return
    end

    local layout = default_layout()
    if not layout then
        layout = ask_layout()
        if not layout then msg("Annule"); return end
    end

    local example = "ex: 0 288 rampe 0 dim"
    local title = "Layout " .. layout .. " : min max x y [types] (" .. example .. ")"
    local function last_input()
        local last = gma.user.getvar(LASTVAR)
        if last and parse_all(last) then return last end
        return "0 360 rampe 0"
    end
    local input = last_input()
    while true do
        input = gma.textinput(title, input)
        if not input or input == "" then msg("Annule"); return end
        local err
        if input:lower():match("^%s*layout%s*$") then
            forget_default()
            layout = ask_layout()
            if not layout then msg("Annule"); return end
            input = last_input()
        else
            local p
            p, err = parse_all(input)
            if p then
                p.layout = p.layout or layout
                err = apply(p)
            end
            if not err then
                gma.user.setvar(LASTVAR, input)
                return
            end
            msg("Rien applique : " .. err)
        end
        title = (err and (err .. " / ") or ("Layout " .. layout .. " : ")) .. example
    end
end
