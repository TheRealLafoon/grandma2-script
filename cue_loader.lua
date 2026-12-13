-- cue_loader
-- Author: Samuel Lafond
-- Date: 12-12-2026
-- Version: 0.2 (remplace GenerateExeIterator)
--
-- Genere une sequence de selection (CMD seulement, aucune fixture) pour une
-- sequence de "looks" posee sur un executeur.
-- Un cue de selection par cue de look ; chaque cue fait :
--     Load Cue <N> Executor $<VAR>
-- Load prepare le cue sans evenement : rien ne part avant le bump.
-- L'executeur vise est lu dans une variable utilisateur, qu'on change avec
-- la macro "set_<VAR>" (pas besoin de regenerer la selection).
--
-- Noms automatiques, deduits de la sequence posee sur l'executeur :
--   sequence loader : <seq>_loader      variable : <SEQ>_EXE
--   macro           : set_<SEQ>_EXE
--
-- Utilisation :
--   Plugin X                     -> demande seulement l'executeur
--   Plugin X "1.101"             -> aucune question
--   Plugin X "1.101 VAR SELNAME" -> aucune question, noms imposes
-- Avec un argument, le loader existant est ecrase et le programmer vide
-- sans confirmation.
--
-- Nettoyage (apres avoir supprime une sequence *_loader du pool) :
--   Plugin X "clean"        -> liste les macros/variables orphelines
--   Plugin X "clean force"  -> les supprime
--   Plugin X puis "clean"   -> liste dans une popup et demande confirmation
-- Un loader dont la variable pointe un executeur vide est signale, pas supprime.
-- Le nettoyage se base sur les noms : un loader renomme a la main sera vu
-- comme orphelin (d'ou la liste avant suppression).
--
-- Plugin autonome : n'a pas besoin de utility.lua.

local getO = gma.show.getobj
local getP = gma.show.property

local function msg(text)
	gma.feedback("[cue_loader] " .. text)
	gma.echo("[cue_loader] " .. text)
end

-- enleve guillemets, remplace espaces et caracteres speciaux par _
local function clean(name)
	if not name then return "noname" end
	name = name:gsub('"', ''):gsub("'", "")
	name = name:gsub("%s+", "_"):gsub("[^%w_%-]", "_")
	return name
end

local function split(text)
	local t = {}
	for w in string.gmatch(text or "", "%S+") do t[#t + 1] = w end
	return t
end

-- 1 -> "1", 1.5 -> "1.5"
local function num_str(n)
	if n == math.floor(n) then return string.format("%d", n) end
	return tostring(n)
end

-- Sequence posee sur l'executeur : propriete "Sequence" ("Seq 1(3)"),
-- sinon le nom de l'executeur.
local function exe_sequence(exe_handle)
	local prop = getP.get(exe_handle, "Sequence")
	if prop then
		local num = string.match(tostring(prop), "(%d+)")
		if num then
			local h = getO.handle("Sequence " .. num)
			if h then return h end
		end
	end
	local name = getP.get(exe_handle, "Name")
	if name then
		return getO.handle('Sequence "' .. name .. '"')
	end
	return nil
end

-- Cues de la sequence, cue 0 exclu
local function cue_list(seq_handle)
	local cues = {}
	for i = 0, getO.amount(seq_handle) - 1 do
		local c = getO.child(seq_handle, i)
		if c then
			local n = tonumber(getO.number(c))
			if n and n > 0 then
				local label = getO.label(c) or ("cue " .. num_str(n))
				cues[#cues + 1] = { num = num_str(n), label = (label:gsub('"', '')) }
			end
		end
	end
	return cues
end

local function first_free(kind)
	for n = 1, 9999 do
		if getO.handle(kind .. " " .. n) == nil then return n end
	end
	return nil
end

-- Objets du pool : { num, label }
local function pool_list(kind)
	local list = {}
	for n = 1, 9999 do
		local h = getO.handle(kind .. " " .. n)
		if h then list[#list + 1] = { num = n, label = getO.label(h) or "" } end
	end
	return list
end

-- Nettoyage : une macro set_<KEY>_EXE sans sequence <key>_loader est orpheline
-- -> on supprime la macro et la variable <KEY>_EXE.
-- mode : "report" (liste seulement), "confirm" (popup), "force" (sans question)
local function clean_loaders(mode)
	local loaders = {}
	for _, s in ipairs(pool_list("Sequence")) do
		loaders[string.upper(s.label)] = true
	end

	local orphans, broken = {}, {}
	for _, m in ipairs(pool_list("Macro")) do
		local key = string.match(m.label, "^set_(.+)_EXE$")
		if key then
			local var = key .. "_EXE"
			if loaders[string.upper(key) .. "_LOADER"] then
				local exe = gma.user.getvar(var)
				if not exe or getO.handle("Executor " .. exe) == nil then
					broken[#broken + 1] = var .. " = " .. tostring(exe)
				end
			else
				orphans[#orphans + 1] = { macro = m.num, label = m.label, var = var }
			end
		end
	end

	for _, b in ipairs(broken) do
		msg("Attention : loader present mais executeur vide : $" .. b)
	end
	if #orphans == 0 then msg("Rien a nettoyer"); return end

	local text = ""
	for _, o in ipairs(orphans) do
		text = text .. string.format('macro %d "%s" + $%s\n', o.macro, o.label, o.var)
		msg(string.format('Orphelin : macro %d "%s" + $%s', o.macro, o.label, o.var))
	end

	if mode == "report" then
		msg('Rien supprime. Pour supprimer : Plugin X "clean force"')
		return
	end
	if mode == "confirm" and not gma.gui.confirm("cue_loader : nettoyage",
		"Supprimer ces objets ?\n" .. text) then
		msg("Annule"); return
	end

	for _, o in ipairs(orphans) do
		gma.cmd(string.format("Delete Macro 1.%d /nc", o.macro))
		gma.user.setvar(o.var, nil)
	end
	msg(#orphans .. " loader(s) nettoye(s)")
end

local function cue_loader(arg)
	local args = split(arg)
	local interactive = (#args == 0)

	if args[1] == "clean" then
		clean_loaders(args[2] == "force" and "force" or "report")
		return
	end

	-- 1. executeur des looks (ou "clean")
	local exe = args[1] or gma.textinput("Executeur des looks (ex: 1.101) ou clean", "")
	if not exe or exe == "" then msg("Annule"); return end
	if exe == "clean" then clean_loaders("confirm"); return end
	local exe_handle = getO.handle("Executor " .. exe)
	if exe_handle == nil then msg("Executeur " .. exe .. " vide ou introuvable"); return end

	local seq_handle = exe_sequence(exe_handle)
	if seq_handle == nil then msg("Aucune sequence sur l'executeur " .. exe); return end
	-- label = nom sans le numero ("strobe_led" et non "strobe_led 1")
	local seq_name = getO.label(seq_handle) or ("seq" .. getO.number(seq_handle))

	local cues = cue_list(seq_handle)
	if #cues == 0 then msg("La sequence " .. seq_name .. " n'a aucun cue"); return end

	-- 2. noms deduits de la sequence des looks (args 2 et 3 : surcharge optionnelle)
	local var = clean(((args[2] or (string.upper(clean(seq_name)) .. "_EXE")):gsub("^%$", "")))
	local sel = clean(args[3] or (clean(seq_name) .. "_loader"))

	if interactive and not gma.gui.confirm("cue_loader",
		"Le programmer va etre vide (ClearAll). Continuer ?") then
		msg("Annule"); return
	end
	gma.cmd("ClearAll")

	-- 3. sequence de selection : reutilisee si elle existe, sinon creee
	local sel_handle = getO.handle('Sequence "' .. sel .. '"')
	local sel_num
	if sel_handle then
		if interactive and not gma.gui.confirm("cue_loader", sel .. " existe deja, ecraser ?") then
			msg("Annule"); return
		end
		sel_num = tonumber(getO.number(sel_handle))
		gma.cmd(string.format("Delete Sequence %d Cue 1 Thru 9999 /nc", sel_num))
	else
		sel_num = first_free("Sequence")
		if sel_num == nil then msg("Aucune sequence libre"); return end
	end

	for i, cue in ipairs(cues) do
		gma.cmd(string.format("Store Sequence %d Cue %d /nc", sel_num, i))
		gma.cmd(string.format('Label Sequence %d Cue %d "%s"', sel_num, i, cue.label))
		gma.cmd(string.format('Assign Sequence %d Cue %d /cmd="Load Cue %s Executor $%s"',
			sel_num, i, cue.num, var))
	end
	gma.cmd(string.format('Label Sequence %d "%s"', sel_num, sel))

	-- 4. variable : valeur = numero de l'executeur (ex: 1.101)
	gma.user.setvar(var, exe)

	-- 5. macro pour changer l'executeur plus tard.
	--    "@" en fin de ligne : la commande attend la saisie (ex: 1.101 + Please).
	local macro = "set_" .. var
	local macro_num
	local macro_handle = getO.handle('Macro "' .. macro .. '"')
	if macro_handle then
		macro_num = tonumber(getO.number(macro_handle))
	else
		macro_num = first_free("Macro")
		if macro_num == nil then msg("Aucune macro libre"); return end
		gma.cmd(string.format("Store Macro 1.%d /nc", macro_num))
		gma.cmd(string.format('Label Macro 1.%d "%s"', macro_num, macro))
		gma.cmd(string.format("Store Macro 1.%d.1 /nc", macro_num))
	end
	gma.cmd(string.format('Assign Macro 1.%d.1 /cmd="SetUserVar $%s = @"', macro_num, var))

	msg(string.format('Sequence %d "%s" : %d cues -> Executor $%s (= %s), macro %d "%s"',
		sel_num, sel, #cues, var, exe, macro_num, macro))
end

return cue_loader
