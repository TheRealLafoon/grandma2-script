-- chase_loader
-- Author: Samuel Lafond
-- Date: 12-12-2026
-- Version: 0.2
--
-- Variante de cue_loader pour une sequence de chases posee sur un
-- executeur en Toggle (un cue = un chase).
--
-- Genere une sequence loader <seq>_<page>_<exe>_chase_loader ; chaque cue :
--     Load Cue <N> Executor <X>; Assign Go ExecButton1 <X>
-- Choisir un chase prepare le cue et met le bouton de X en Go : le bump part
-- sur le chase choisi, que X soit actif ou non.
--
-- Chaque cue de la sequence de chases recoit dans son CMD :
--     Assign Toggle ExecButton1 <X>
-- (ajoute apres un ";" si le cue a deja un CMD). Des qu'un chase demarre, le
-- bouton repasse en Toggle : le bump suivant eteint.
-- Meme sequence sur plusieurs executeurs (worlds) : une commande par
-- executeur, une par passage du plugin.
-- L'executeur des chases est regle en Toggle et Restart=Current : un Toggle
-- rallume sur le chase en cours au lieu de revenir au premier.
--
-- Utilisation :
--   Plugin X                -> demande l'executeur (ex: 1.105) ou "clean"
--   Plugin X "1.105"        -> genere / met a jour
--   Plugin X "clean"        -> liste les chase loaders obsoletes
--   Plugin X "clean force"  -> les supprime et retire leur commande Toggle
--                              des cues de la sequence de chases
-- Relancer le plugin apres avoir ajoute des cues de chase.
-- Ne touche pas aux loaders de cue_loader (*_loader sans "chase").
--
-- Le CMD existant est lu via un export XML de la sequence (importexport).
-- Un CMD qui contient des guillemets n'est pas modifie (signale).
--
-- Plugin autonome.

local getO = gma.show.getobj
local TMP = "chase_loader_tmp"

local function msg(text)
	gma.feedback("[chase_loader] " .. text)
	gma.echo("[chase_loader] " .. text)
end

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

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- Sequence posee sur l'executeur : parent de son premier cue
local function exe_sequence(exe)
	local cue = getO.handle("Executor " .. exe .. " Cue Thru")
	if cue == nil then return nil end
	return getO.parent(cue)
end

local function seq_label(seq_handle)
	return clean(getO.label(seq_handle) or ("seq" .. tostring(getO.number(seq_handle))))
end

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

local function sequence_list()
	local list = {}
	for n = 1, 9999 do
		local h = getO.handle("Sequence " .. n)
		if h then list[#list + 1] = { num = n, label = getO.label(h) or "" } end
	end
	return list
end

local function parse_loader(label)
	return string.match(label, "^(.+)_(%d+)_(%d+)_chase_loader$")
end

---------------------------------------------------------------------------
-- Lecture des CMD (part 0) via export XML
---------------------------------------------------------------------------

local function unescape(s)
	s = s:gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&lt;", "<"):gsub("&gt;", ">")
	return (s:gsub("&amp;", "&"))
end

-- number="2" sub_number="500" -> "2.5"
local function cue_number(n, sub)
	sub = tonumber(sub)
	if sub == 0 then return n end
	local dec = string.format("%03d", sub):gsub("0+$", "")
	return n .. "." .. dec
end

-- { ["0.5"] = "cmd", ... } pour la part 0 de chaque cue
local function read_cmds(seq_num)
	local path = gma.show.getvar("PATH") .. "/importexport/" .. TMP .. ".xml"
	gma.cmd(string.format("Export Sequence %d %s /overwrite", seq_num, TMP))
	local f = io.open(path, "r")
	if not f then return nil end
	local xml = f:read("*a")
	f:close()
	os.remove(path)

	local cmds = {}
	for body in string.gmatch(xml, "<Cue index=\"%d+\">(.-)</Cue>") do
		local n, sub = string.match(body, '<Number number="(%d+)" sub_number="(%d+)"')
		if n then
			local part0 = string.match(body, '<CuePart index="0"[^>]*>(.-)</CuePart>') or ""
			local text = string.match(part0, "<macro_text>(.-)</macro_text>") or ""
			cmds[cue_number(n, sub)] = unescape(text)
		end
	end
	return cmds
end

-- Decoupe un CMD en commandes (separees par ;)
local function commands(cmd)
	local list = {}
	for c in string.gmatch(cmd or "", "[^;]+") do
		c = trim(c)
		if c ~= "" then list[#list + 1] = c end
	end
	return list
end

local function write_cmd(seq_num, cue_num, list)
	local text = table.concat(list, "; ")
	if text == "" then text = " " end -- " " vide le CMD ("" ne fait rien)
	gma.cmd(string.format('Assign Sequence %d Cue %s Part 0 /cmd="%s"', seq_num, cue_num, text))
end

-- Ajoute (add=true) ou retire la commande Toggle de X dans chaque cue
local function update_toggle(seq_num, cues, exe, add)
	local target = "assign toggle execbutton1 " .. exe
	local cmds = read_cmds(seq_num)
	if cmds == nil then msg("Export illisible : CMD des chases non modifies"); return end

	for _, cue in ipairs(cues) do
		local current = cmds[cue.num] or ""
		if string.find(current, '"', 1, true) then
			msg("Cue " .. cue.num .. " : CMD avec guillemets, ajoute a la main : Assign Toggle ExecButton1 " .. exe)
		else
			local list, found = {}, false
			for _, c in ipairs(commands(current)) do
				if string.lower(c) == target then
					found = true
					if add then list[#list + 1] = c end
				else
					list[#list + 1] = c
				end
			end
			if add and not found then
				list[#list + 1] = "Assign Toggle ExecButton1 " .. exe
				write_cmd(seq_num, cue.num, list)
			elseif not add and found then
				write_cmd(seq_num, cue.num, list)
			end
		end
	end
end

---------------------------------------------------------------------------

-- Renvoie un message d'erreur si l'executeur n'est pas utilisable, sinon nil
-- (rien n'est modifie avant ces verifications).
local function generate(exe, interactive)
	local page, num = string.match(exe, "^(%d+)%.(%d+)$")
	-- messages courts : ils s'affichent dans le titre de la saisie (~40 car.)
	if not page then return exe .. " : format page.exe" end

	local seq_handle = exe_sequence(exe)
	if seq_handle == nil then return exe .. " vide" end
	local name = seq_label(seq_handle)
	if string.match(name, "_loader$") then return exe .. " est un loader" end
	local look_num = tonumber(getO.number(seq_handle))

	local cues = cue_list(seq_handle)
	if #cues == 0 then return exe .. " : aucun cue" end

	local loader = name .. "_" .. page .. "_" .. num .. "_chase_loader"
	if getO.handle('Sequence "' .. name .. "_" .. page .. "_" .. num .. '_loader"') then
		msg("Attention : un loader cue_loader existe aussi pour " .. exe)
	end

	local loader_handle = getO.handle('Sequence "' .. loader .. '"')
	local seq_num
	if loader_handle then
		if interactive and not gma.gui.confirm("chase_loader", loader .. " existe deja, mettre a jour ?") then
			msg("Annule"); return
		end
		seq_num = tonumber(getO.number(loader_handle))
	else
		seq_num = first_free("Sequence")
		if seq_num == nil then msg("Aucune sequence libre"); return end
	end

	gma.cmd("BlindEdit On")
	gma.cmd("ClearAll")
	for i, cue in ipairs(cues) do
		if getO.handle(string.format("Sequence %d Cue %d", seq_num, i)) == nil then
			gma.cmd(string.format("Store Sequence %d Cue %d /nc", seq_num, i))
		end
		gma.cmd(string.format('Label Sequence %d Cue %d "%s"', seq_num, i, cue.label))
		gma.cmd(string.format('Assign Sequence %d Cue %d /cmd="Load Cue %s Executor %s; Assign Go ExecButton1 %s"',
			seq_num, i, cue.num, exe, exe))
	end
	gma.cmd("ClearAll")
	gma.cmd("BlindEdit Off")

	if getO.handle(string.format("Sequence %d Cue %d Thru", seq_num, #cues + 1)) then
		gma.cmd(string.format("Delete Sequence %d Cue %d Thru 9999 /nc", seq_num, #cues + 1))
	end
	gma.cmd(string.format('Label Sequence %d "%s"', seq_num, loader))

	-- sequence de chases : commande Toggle dans le CMD de chaque cue
	update_toggle(look_num, cues, exe, true)

	-- executeur des chases : bouton en Toggle, Restart=Current pour garder le
	-- cue courant entre deux Toggle
	gma.cmd("Assign Toggle ExecButton1 " .. exe)
	gma.cmd("Assign Executor " .. exe .. " /restart=current")

	msg(string.format('Sequence %d "%s" : %d chases -> Executor %s', seq_num, loader, #cues, exe))
	if interactive then
		gma.gui.msgbox("chase_loader", string.format("%s : %s\nSequence %d, %d chases -> Executor %s",
			loader_handle and "Mis a jour" or "Cree", loader, seq_num, #cues, exe))
	end
end

local function clean_loaders(mode)
	local all = sequence_list()
	local obsolete = {}
	for _, s in ipairs(all) do
		local prefix, page, num = parse_loader(s.label)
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
				obsolete[#obsolete + 1] = { num = s.num, label = s.label, why = why, prefix = prefix, exe = exe }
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
	if mode == "confirm" and not gma.gui.confirm("chase_loader : nettoyage",
		"Supprimer ces loaders ?\n" .. text) then
		msg("Annule"); return
	end

	for _, o in ipairs(obsolete) do
		gma.cmd(string.format("Delete Sequence %d /nc", o.num))
		-- retire "Assign Toggle ExecButton1 <exe>" des sequences de chases du meme nom
		for _, s in ipairs(all) do
			if clean(s.label) == o.prefix then
				local h = getO.handle("Sequence " .. s.num)
				if h then update_toggle(s.num, cue_list(h), o.exe, false) end
			end
		end
	end
	msg(#obsolete .. " chase loader(s) supprime(s)")
end

local function chase_loader(arg)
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
	local title = "Executeur des chases (ex: 1.105) ou clean"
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

return chase_loader
