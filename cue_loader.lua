-- cue_loader
-- Author: Samuel Lafond
-- Date: 12-12-2026
-- Version: 0.5 (remplace GenerateExeIterator)
--
-- Genere une sequence "loader" (CMD seulement, aucune fixture) pour la
-- sequence de looks posee sur un executeur.
-- Un cue de loader par cue de look ; chaque cue fait :
--     Load Cue <N> Executor <page.exe>
-- Load prepare le cue sans evenement : rien ne part avant le bump.
--
-- Un loader par executeur. Son nom porte la sequence et l'executeur :
--     <seq>_<page>_<exe>_loader      ex : strobe_led_1_101_loader
-- La meme sequence peut donc etre sur plusieurs executeurs (worlds
-- differents) : chaque executeur a son loader.
-- Deplacer un executeur : lancer le plugin sur le nouveau, reassigner le
-- loader, puis lancer le nettoyage.
--
-- Utilisation :
--   Plugin X              -> demande l'executeur (ou "clean")
--   Plugin X "1.101"      -> genere / met a jour le loader de 1.101
--   Plugin X "clean"      -> liste les loaders obsoletes
--   Plugin X "clean force"-> les supprime
-- Un loader est obsolete si son executeur est vide ou porte une autre
-- sequence que celle de son nom.
--
-- Les cues sont stockes depuis le programmer Blind Edit : le programmer
-- normal n'est jamais touche. Un loader existant est mis a jour sur place
-- (label + CMD) : il garde son assignation d'executeur.
--
-- Plugin autonome : n'a pas besoin de utility.lua.

local getO = gma.show.getobj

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

-- Sequence posee sur l'executeur : parent de son premier cue.
-- ("Executor X Cue Thru" = premier cue, quel que soit son numero, ex. 0.5)
local function exe_sequence(exe)
	local cue = getO.handle("Executor " .. exe .. " Cue Thru")
	if cue == nil then return nil end
	return getO.parent(cue)
end

local function seq_label(seq_handle)
	return clean(getO.label(seq_handle) or ("seq" .. tostring(getO.number(seq_handle))))
end

-- Cues de la sequence (index 0 = cue 0, ignore). Les numeros sont des chaines.
local function cue_list(seq_handle)
	local cues = {}
	for i = 1, getO.amount(seq_handle) - 1 do
		local c = getO.child(seq_handle, i)
		if c then
			local num = tostring(getO.number(c))
			local label = getO.label(c) or ("cue " .. num)
			cues[#cues + 1] = { num = num, label = (label:gsub('"', '')) }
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

-- Sequences du pool : { num, label }
local function sequence_list()
	local list = {}
	for n = 1, 9999 do
		local h = getO.handle("Sequence " .. n)
		if h then list[#list + 1] = { num = n, label = getO.label(h) or "" } end
	end
	return list
end

-- Nettoyage. mode : "report" (liste), "confirm" (popup), "force" (sans question)
local function clean_loaders(mode)
	local obsolete = {}
	for _, s in ipairs(sequence_list()) do
		local prefix, page, num = string.match(s.label, "^(.+)_(%d+)_(%d+)_loader$")
		if prefix then
			local exe = page .. "." .. num
			local seq = exe_sequence(exe)
			local why
			if seq == nil then
				why = "executeur " .. exe .. " vide"
			elseif seq_label(seq) ~= prefix then
				why = "executeur " .. exe .. " porte " .. seq_label(seq)
			end
			if why then
				obsolete[#obsolete + 1] = { num = s.num, label = s.label, why = why }
			end
		end
	end

	if #obsolete == 0 then msg("Rien a nettoyer"); return end

	local text = ""
	for _, o in ipairs(obsolete) do
		local line = string.format('sequence %d "%s" (%s)', o.num, o.label, o.why)
		text = text .. line .. "\n"
		msg("Obsolete : " .. line)
	end

	if mode == "report" then
		msg('Rien supprime. Pour supprimer : Plugin X "clean force"')
		return
	end
	if mode == "confirm" and not gma.gui.confirm("cue_loader : nettoyage",
		"Supprimer ces loaders ?\n" .. text) then
		msg("Annule"); return
	end

	for _, o in ipairs(obsolete) do
		gma.cmd(string.format("Delete Sequence %d /nc", o.num))
	end
	msg(#obsolete .. " loader(s) supprime(s)")
end

-- Renvoie un message d'erreur si l'executeur n'est pas utilisable, sinon nil
-- (rien n'est modifie avant ces verifications).
local function generate(exe, interactive)
	local page, num = string.match(exe, "^(%d+)%.(%d+)$")
	-- messages courts : ils s'affichent dans le titre de la saisie (~40 car.)
	if not page then return exe .. " : format page.exe" end

	local seq_handle = exe_sequence(exe)
	if seq_handle == nil then return exe .. " vide" end
	local name = seq_label(seq_handle)
	if string.match(name, "_loader$") then
		return exe .. " est un loader"
	end

	local cues = cue_list(seq_handle)
	if #cues == 0 then return exe .. " : aucun cue" end

	local loader = name .. "_" .. page .. "_" .. num .. "_loader"

	-- loader mis a jour s'il existe (il garde son assignation), sinon cree
	local loader_handle = getO.handle('Sequence "' .. loader .. '"')
	local seq_num
	if loader_handle then
		if interactive and not gma.gui.confirm("cue_loader", loader .. " existe deja, mettre a jour ?") then
			msg("Annule"); return
		end
		seq_num = tonumber(getO.number(loader_handle))
	else
		seq_num = first_free("Sequence")
		if seq_num == nil then msg("Aucune sequence libre"); return end
	end

	-- Store depuis le programmer Blind Edit : le programmer normal n'est pas touche
	gma.cmd("BlindEdit On")
	gma.cmd("ClearAll")
	for i, cue in ipairs(cues) do
		-- Un cue existant est garde, seuls label et CMD sont reecrits.
		-- (Vider la sequence la ferait supprimer par la MA, avec son assignation.)
		if getO.handle(string.format("Sequence %d Cue %d", seq_num, i)) == nil then
			gma.cmd(string.format("Store Sequence %d Cue %d /nc", seq_num, i))
		end
		gma.cmd(string.format('Label Sequence %d Cue %d "%s"', seq_num, i, cue.label))
		gma.cmd(string.format('Assign Sequence %d Cue %d /cmd="Load Cue %s Executor %s"',
			seq_num, i, cue.num, exe))
	end
	gma.cmd("ClearAll")
	gma.cmd("BlindEdit Off")

	-- cues en trop si la sequence de looks a perdu des cues
	if getO.handle(string.format("Sequence %d Cue %d Thru", seq_num, #cues + 1)) then
		gma.cmd(string.format("Delete Sequence %d Cue %d Thru 9999 /nc", seq_num, #cues + 1))
	end
	gma.cmd(string.format('Label Sequence %d "%s"', seq_num, loader))

	msg(string.format('Sequence %d "%s" : %d cues -> Executor %s', seq_num, loader, #cues, exe))
	if interactive then
		gma.gui.msgbox("cue_loader", string.format("%s : %s\nSequence %d, %d cues -> Executor %s",
			loader_handle and "Mis a jour" or "Cree", loader, seq_num, #cues, exe))
	end
end

local function cue_loader(arg)
	local args = split(arg)

	if args[1] == "clean" then
		clean_loaders(args[2] == "force" and "force" or "report")
		return
	end
	if args[1] then
		local err = generate(args[1], false)
		if err then msg("Rien cree : " .. err) end
		return
	end

	-- interactif : en cas d'erreur, on redemande avec la raison dans le titre
	-- (gma.gui.msgbox ne bloque pas : la saisie s'ouvrirait par-dessus)
	local title = "Executeur des looks (ex: 1.101) ou clean"
	local input = ""
	while true do
		input = gma.textinput(title, input)
		if not input or input == "" then msg("Annule"); return end
		input = (input:gsub("^%s+", ""):gsub("%s+$", ""))
		if input == "clean" then clean_loaders("confirm"); return end
		local err = generate(input, true)
		if not err then return end
		msg("Rien cree : " .. err)
		title = err .. " / exe valide ou clean"
	end
end

return cue_loader
