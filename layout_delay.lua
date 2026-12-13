-- layout_delay
-- Version: 0.7
--
-- Etale un delai sur la selection selon la position des fixtures dans un layout.
-- Les positions sont normalisees de 0 a 1 en x (gauche -> droite) et en y
-- (haut -> bas). Chaque axe passe par une fonction de forme, puis le resultat
-- est ramene entre min et max : la premiere fixture recoit min, la plus tardive max.
--
--   delai = min + (max - min) * (fx(x) + fy(y)) / plus grande somme de la selection
--
-- Avec x et y a 0 (ou min = max), toutes les fixtures recoivent min.
--
-- Formes : const ou 0 (aucun delai sur cet axe), rampe (0 -> 1), inverse (1 -> 0),
--          centre (part du centre vers les bords), bords (des bords vers le centre)
--
-- Types de preset (fin de ligne) : dim pos gobo col beam focus ctrl shap video,
-- ou leurs numeros 1 a 9. Sans type : le type selectionne a la console ($PRESET).
-- Le delai n'est pose que sur les attributs ACTIFS de ces types, fixture par
-- fixture (Fixture ... puis Attribute "DIM" At Delay X). "PresetType + At Delay"
-- creerait une entree de delai sur tous les attributs du type (ex : Curve).
-- Les attributs actifs sont lus en stockant le programmeur dans une sequence
-- temporaire, exportee puis annulee par Oops (le programmeur redevient actif).
-- La selection et le type de preset selectionne sont restaures.
--
-- Layout : celui par defaut (variable utilisateur LAYOUTDELAYDEF). S'il n'est pas
-- configure, le plugin le demande puis propose de le garder par defaut.
-- "L3" en debut de ligne utilise le layout 3 pour cette fois ; "layout" seul
-- oublie le layout par defaut.
--
-- Usage :
--   Plugin layout_delay                          -> saisie (la derniere est proposee)
--   Plugin layout_delay "0 0.3 rampe 0"          -> colonnes 0 thru 0.3, tous types
--   Plugin layout_delay "0 1 rampe rampe dim"    -> dimmer en diagonale 0 thru 1 s
--   Plugin layout_delay "0 0.5 rampe 0 col"      -> puis couleur plus tot : 0 thru 0.5 s
--   Plugin layout_delay "L3 0 0.5 centre 0 pos"  -> layout 3 pour cette fois
--   Plugin layout_delay "layout"                 -> oublie le layout par defaut

local TMP = "layout_delay_tmp"
local LASTVAR = "LAYOUTDELAYLAST"
local DEFVAR = "LAYOUTDELAYDEF"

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

-- Attributs actifs du programmeur : key -> {ATTR = true}.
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
    for attrs in (xml or ""):gmatch("<Channel ([^>]-)/>") do
        local fix = attrs:match('fixture_id="(%d+)"')
        local cha = attrs:match('channel_id="(%d+)"')
        -- Sous-fixture : subfixture_id dans un cue (absent pour la sous-fixture 1)
        local sub = attrs:match('subfixture_id="(%d+)"') or attrs:match('sub_index="(%d+)"')
        local attr = attrs:match('attribute_name="([^"]+)"')
        local key = fix and ("F" .. fix) or (cha and ("C" .. cha))
        if key and attr then
            if sub then key = key .. "." .. sub end
            active[key] = active[key] or {}
            active[key][attr:upper()] = true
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

-- "[L2] 0 0.3 rampe const dim pos" -> {layout (nil = defaut), min, max, fx, fy, types}
local function parse_all(text)
    local w = split(text)
    local p = {}
    local first = w[1] and w[1]:match("^[lL](%d+)$")
    if first then
        p.layout = tonumber(first)
        table.remove(w, 1)
    end
    p.min, p.max = tonumber(w[1] or ""), tonumber(w[2] or "")
    if not p.min then return nil, "delai min manquant" end
    if not p.max then return nil, "delai max manquant" end
    if p.min < 0 or p.max < 0 then return nil, "delai negatif" end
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
        local n = PRESET_WORDS[word] or tonumber(word)
        if not n or not PRESET_NAMES[n] then return nil, "type " .. w[i] .. " inconnu" end
        p.types[#p.types + 1] = n
    end
    if #p.types == 0 then
        -- Type selectionne a la console
        local current = (gma.show.getvar("PRESET") or ""):upper()
        for n, name in ipairs(PRESET_NAMES) do
            if name == current then p.types[1] = n end
        end
        if #p.types == 0 then return nil, "selectionne un type de preset ou ajoute dim, col..." end
    end
    return p
end

local function apply(p)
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

    -- Forme brute puis mise a l'echelle sur le delai max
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

    -- Une commande par attribut et par valeur de delai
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
        return "aucune valeur active de ce type dans la selection"
    end
    table.sort(attr_order)

    local previous = gma.show.getvar("PRESET")
    for _, attr in ipairs(attr_order) do
        local c = cmds[attr]
        for _, d in ipairs(c.order) do
            -- Selection puis attribut en deux commandes : sur une seule ligne,
            -- MA n'applique le delai qu'a la premiere fixture de la liste
            gma.cmd("ClearSelection")
            gma.cmd(table.concat(c.list[d], " + "))
            gma.cmd('Attribute "' .. attr .. '" At Delay ' .. d)
        end
    end
    if previous and previous ~= "" then gma.cmd('PresetType "' .. previous .. '"') end

    -- Restaure la selection d'origine
    gma.cmd("ClearSelection")
    gma.cmd("Group " .. group)
    gma.cmd("Delete Group " .. group .. " /nc")

    local names = {}
    for _, n in ipairs(p.types) do names[#names + 1] = PRESET_NAMES[n]:lower() end
    p.summary = string.format("%d fixtures, layout %d, %s thru %s s, x %s, y %s, %s (%s)",
        #sel, p.layout, fmt(p.min), fmt(p.max), p.nx, p.ny,
        table.concat(names, " "), table.concat(attr_order, " "))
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
            if gma.gui.confirm("layout_delay", "Toujours utiliser le layout " .. n .. " par defaut ?") then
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

    local example = "ex: 0 0.3 rampe 0 dim"
    local title = "Layout " .. layout .. " : min max x y [types] (" .. example .. ")"
    local function last_input()
        local last = gma.user.getvar(LASTVAR)
        if last and parse_all(last) then return last end
        return "0 1 rampe 0"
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
