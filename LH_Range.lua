local ADDON_NAME = ...
local Addon = {}
LH_Range = Addon
local bar, fill, lossFill, healthFrame, healthBar, healthColorCurve, manaFrame, manaBar, manaSpark, gainGlow, lossGlow, protectedGainGlow, protectedLossGlow
local label, cooldownLabel, cooldownClose, cooldownBinding, handle, resizing
local previousCooldownSpell, wasOnCooldown, flashRemaining = nil, false, 0
local lastPower, lastMaximum, lastPowerType, feedbackRemaining, activeGlow
local manaCastEnd
local pendingManaSpellID, pendingManaSpellAt
local spells = {}
local petCharge
local meleeBook
local meleeStrikes = {}
-- Instant targeted strikes, not next-swing modifiers such as Raptor Strike.
local meleeSpellIDs = {
    HUNTER = {2974, 1495}, WARRIOR = {772}, ROGUE = {1752},
    PALADIN = {35395}, SHAMAN = {73899}, DRUID = {22568, 33917},
    DEATHKNIGHT = {49998}, MONK = {100780}, DEMONHUNTER = {162794},
}
local maximumProbeRequested = false
local meleeProbeRequested = false
local distanceSlots = {8, 10, 20, 30, 40}
local defaultClassSpells = {
    HUNTER = {[30] = 1978},
    WARRIOR = {[20] = 100},
    SHAMAN = {[20] = 8042, [30] = 8050, [40] = 403},
}
local currentClass
local function Public(value) return not (issecretvalue and issecretvalue(value)) end
local function UnitFlag(query, ...)
    local ok, value = pcall(query, ...)
    if not ok or not Public(value) then return nil end
    return value == true
end
local function RangeResult(query, ...)
    if type(query) ~= "function" then return nil end
    local ok, result = pcall(query, ...)
    if not ok or not Public(result) then return nil end
    if result == true or result == 1 then return true end
    if result == false or result == 0 then return false end
end
local function SpellName(id)
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
    if GetSpellInfo then return GetSpellInfo(id) end
end
local function RefreshSpells()
    spells.bolt = SpellName(403)
    spells.earthShock = SpellName(8042)
    spells.shock = SpellName(8050)
    spells.heal = SpellName(331)
    spells.attack = SpellName(6603)
    spells.sting = SpellName(1978)
    spells.charge = SpellName(100)
    meleeStrikes = {}
    local _, class = UnitClass("player")
    local known = IsPlayerSpell or IsSpellKnown
    for _, id in ipairs(meleeSpellIDs[class] or {}) do
        if not known or RangeResult(known, id) == true then
            local name = SpellName(id)
            if name then meleeStrikes[#meleeStrikes + 1] = name end
        end
    end
    meleeBook = nil
    if C_SpellBook and C_SpellBook.FindSpellBookSlotForSpell then
        local ok, slot, bank = pcall(C_SpellBook.FindSpellBookSlotForSpell, 6603)
        if ok and Public(slot) and type(slot) == "number" and Public(bank) then
            meleeBook = {slot = slot, bank = bank, modern = true}
        end
    elseif GetNumSpellTabs and GetSpellTabInfo and GetSpellBookItemInfo then
        for tab = 1, GetNumSpellTabs() do
            local _, _, offset, count = GetSpellTabInfo(tab)
            for slot = offset + 1, offset + count do
                local kind, id = GetSpellBookItemInfo(slot, "spell")
                if Public(kind) and Public(id) and kind == "SPELL" and id == 6603 then
                    meleeBook = {slot = slot, bank = "spell", modern = false}
                    break
                end
            end
            if meleeBook then break end
        end
    end
    -- Populate the Classic-era maximum-range probe before a near-range check.
    if not maximumProbeRequested and C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(18904)
        maximumProbeRequested = true
    end
    if not meleeProbeRequested and C_Item and C_Item.RequestLoadItemDataByID then
        C_Item.RequestLoadItemDataByID(8149)
        meleeProbeRequested = true
    end
    petCharge = nil
    local chargeName = SpellName(7371)
    local modern = C_SpellBook and C_SpellBook.HasPetSpells and C_SpellBook.GetSpellBookItemInfo
        and Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Pet
    local getCount = modern and C_SpellBook.HasPetSpells or HasPetSpells
    if not chargeName or type(getCount) ~= "function" then return end
    local ok, count = pcall(getCount)
    if not ok or not Public(count) or type(count) ~= "number" then return end
    for slot = 1, count do
        local name
        if modern then
            local info = C_SpellBook.GetSpellBookItemInfo(slot, Enum.SpellBookSpellBank.Pet)
            if info then name = info.name or (info.spellID and SpellName(info.spellID)) end
        elseif GetSpellBookItemName then
            name = GetSpellBookItemName(slot, "pet")
        elseif GetSpellBookItemInfo then
            local kind, id = GetSpellBookItemInfo(slot, "pet")
            if kind == "SPELL" then name = SpellName(id) end
        end
        if Public(name) and name == chargeName then
            petCharge = {slot = slot, modern = modern and true or false, name = name}
            break
        end
    end
end
local function InRange(name)
    if not name then return nil end
    local query = IsSpellInRange or (C_Spell and C_Spell.IsSpellInRange)
    if not query then return nil end
    return RangeResult(query, name, "target")
end

local function ClassSpells()
    return LH_RangeDB and type(LH_RangeDB.spells) == "table" and LH_RangeDB.spells or nil
end

local function ConfiguredSpell(id)
    if type(id) == "string" then
        return id ~= "" and id or nil
    end
    if type(id) ~= "number" or id < 1 or id % 1 ~= 0 then return nil end
    local known = IsPlayerSpell or IsSpellKnown
    if known and RangeResult(known, id) ~= true then return nil end
    return SpellName(id)
end
local function ApproximateMelee()
    local query = IsItemInRange or (C_Item and C_Item.IsItemInRange)
    local near = RangeResult(query, 8149, "target")
    if near == false then return false end
    -- A five-yard item can exclude melee, but cannot prove weapon reach.
    if near == true then return nil, true end
end
local function MeleeRange()
    local config = ClassSpells()
    if config and config.melee then
        local name = ConfiguredSpell(config.melee)
        if name then
            local result = InRange(name)
            if result ~= nil then return result end
        end
    end
    for _, name in ipairs(meleeStrikes) do
        local strike = InRange(name)
        if strike ~= nil then return strike end
    end
    -- Attack can return 1 even at long distance when no range check exists.
    -- Never interpret that value as evidence of melee reach.
    local hasRange = SpellHasRange or (C_Spell and C_Spell.SpellHasRange)
    if RangeResult(hasRange, spells.attack) ~= true then return ApproximateMelee() end
    local getAction = GetActionInfo or (C_ActionBar and C_ActionBar.GetActionInfo)
    local actionRange = IsActionInRange or (C_ActionBar and C_ActionBar.IsActionInRange)
    if getAction and actionRange then
        for slot = 1, 120 do
            local ok, kind, id = pcall(getAction, slot)
            if ok and Public(kind) and Public(id) and kind == "spell" and id == 6603 then
                local result = RangeResult(actionRange, slot, "target")
                if result ~= nil then return result end
            end
        end
    end
    if meleeBook then
        local query
        if meleeBook.modern then
            query = C_SpellBook and C_SpellBook.IsSpellBookItemInRange
        else
            query = IsSpellInRange
        end
        local result = RangeResult(query, meleeBook.slot, meleeBook.bank, "target")
        if result ~= nil then return result end
    end
    local attack = InRange(spells.attack)
    if attack ~= nil then return attack end
    return ApproximateMelee()
end

local WithinEightYards, WithinStingMaximum, PetChargeInRange
local function ConfiguredRange()
    local config = ClassSpells()
    if not config or not config.custom then return nil end
    local melee, approximate = MeleeRange()
    if melee == true or (melee == nil and approximate) then
        return "Melee Range", .45, .45, .45
    end
    local first, rejected = nil, false
    for _, yards in ipairs(distanceSlots) do
        local name = ConfiguredSpell(config[yards])
        if name then
            local result = InRange(name)
            if result == true and not first then first = name end
            if result == false then rejected = true end
        end
    end
    local near
    if rejected and not first then
        near = WithinEightYards()
        if near == true then return "Dead Zone", .8, .12, .12 end
    end
    if currentClass == "HUNTER" and PetChargeInRange() == true then
        return petCharge.name, 1, .82, 0
    end
    if first then return first, .15, .7, .2, first end
    if near == false then return "Out of Range", .8, .12, .12 end
    if rejected and WithinStingMaximum() == false then return "Out of Range", .8, .12, .12 end
    if rejected then return "Out of Range", .8, .12, .12 end
    if melee == false then return "Out of Melee Range", .8, .12, .12 end
    return "Out of Range", .8, .12, .12
end
function WithinEightYards()
    local query = IsItemInRange or (C_Item and C_Item.IsItemInRange)
    -- Eight-yard probes listed by LibRangeCheck; no library dependency.
    for _, id in ipairs({34368, 33278, 29052}) do
        local result = RangeResult(query, id, "target")
        if result ~= nil then return result end
    end
end
function WithinStingMaximum()
    local query = IsItemInRange or (C_Item and C_Item.IsItemInRange)
    -- Zorbin's Ultra-Shrinker is a Classic-era 35-yard probe. Unlike the
    -- eight-yard items above, it does not require later-expansion item data.
    return RangeResult(query, 18904, "target")
end
function PetChargeInRange()
    if not petCharge or RangeResult(UnitExists, "pet") ~= true
        or RangeResult(UnitIsDeadOrGhost, "pet") ~= false then return nil end
    if petCharge.modern and C_SpellBook and C_SpellBook.IsSpellBookItemInRange then
        return RangeResult(C_SpellBook.IsSpellBookItemInRange, petCharge.slot, Enum.SpellBookSpellBank.Pet, "target")
    end
    -- The pet spellbook bank is essential: a player spell query uses a different origin.
    return RangeResult(IsSpellInRange, petCharge.slot, "pet", "target")
end
local function HunterRange()
    local melee, approximate = MeleeRange()
    if melee then return "Melee Range", .45, .45, .45 end
    local sting = InRange(spells.sting)
    local near = sting == false and WithinEightYards()
    if sting == false and near == nil then
        -- A readable maximum-range check disambiguates "too close" from "too far".
        -- Serpent Sting rejects the near interval; melee has already been excluded.
        near = WithinStingMaximum()
    end
    if melee == false and sting == false and near == true then
        return "Dead Zone", .8, .12, .12
    end
    if approximate and sting ~= true and near ~= false then return "Melee Range", .45, .45, .45 end
    if PetChargeInRange() == true then return petCharge.name, 1, .82, 0 end
    if sting == true then return "In Range", .15, .7, .2, spells.sting end
    if sting == false and near == false then return "Out of Range", .8, .12, .12 end
    return "Out of Range", .8, .12, .12
end
local warriorZone
local function WarriorRange()
    -- Rend (melee) and Charge (normally 8-25 yards) leave a dead zone between them.
    -- Only four states exist: Melee Range, In Range, Dead Zone, Out of Range.
    local melee, approximate = MeleeRange()
    if melee or (melee == nil and approximate) then warriorZone = "Melee Range"; return warriorZone, .45, .45, .45 end
    local charge = InRange(spells.charge)
    if charge == true then warriorZone = "In Range"; return warriorZone, .15, .7, .2, spells.charge end
    -- Charge rejects both "too close" and "too far"; item probes tell them apart.
    local near = charge == false and WithinEightYards() or nil
    if charge == false and near == nil and WithinStingMaximum() == false then near = false end
    if charge == false and near == nil then
        -- Probes unreadable: targets leave melee through the dead zone and leave Charge range outward.
        near = warriorZone == "Melee Range" or warriorZone == "Dead Zone"
    end
    if near then warriorZone = "Dead Zone"; return warriorZone, .8, .12, .12 end
    warriorZone = "Out of Range"
    return warriorZone, .8, .12, .12
end
local function StandardWidth()
    local reference = LH_ExpBarFrame or Minimap
    return reference and reference:GetWidth() * reference:GetEffectiveScale() / bar:GetEffectiveScale() or 140
end
local function UpdateSize()
    bar:SetSize(math.max(70, StandardWidth() * LH_RangeDB.widthFactor), 20 * LH_RangeDB.heightFactor)
    if healthFrame then healthFrame:SetHeight(12 * LH_RangeDB.heightFactor) end
    if manaFrame then manaFrame:SetHeight(12 * LH_RangeDB.heightFactor) end
end
local function SavePosition()
    local x, y = bar:GetCenter()
    if not x or not y then return end
    local scale = bar:GetEffectiveScale() / UIParent:GetEffectiveScale()
    LH_RangeDB.position = {x = x * scale, y = y * scale}
    bar:ClearAllPoints()
    bar:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x * scale, y * scale)
end
local function StopMoving()
    bar:StopMovingOrSizing()
    SavePosition()
end
local function FinishResize()
    if resizing then
        resizing = nil
        SavePosition()
        if Addon.RefreshSettings then Addon:RefreshSettings() end
    end
end
local function RestorePosition()
    bar:ClearAllPoints()
    local p = LH_RangeDB.position
    if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" then
        bar:SetPoint("CENTER", UIParent, "BOTTOMLEFT", p.x, p.y)
    else
        bar:SetPoint("CENTER", UIParent, "CENTER", 0, -120)
    end
end
local powerColors = {
    [1] = {.8, .12, .12}, -- Rage
    [2] = {1, .5, .25}, -- Focus
    [3] = {1, .82, 0}, -- Energy
    [6] = {0, .82, 1}, -- Runic Power
    [17] = {.79, .26, .99}, -- Fury
}

local function MeleePower()
    if not UnitPowerType or not UnitPower or not UnitPowerMax then return end
    local okType, powerType, token = pcall(UnitPowerType, "player")
    if not okType or not Public(powerType) or type(powerType) ~= "number" or powerType <= 0 then return end
    local okValue, value = pcall(UnitPower, "player", powerType)
    local okMax, maximum = pcall(UnitPowerMax, "player", powerType)
    if not okValue or not okMax then return end
    local readable = Public(value) and Public(maximum)
    if readable and (type(value) ~= "number" or type(maximum) ~= "number" or maximum <= 0) then return end
    local color = powerColors[powerType] or {.7, .55, .85}
    if PowerBarColor then
        local entry = PowerBarColor[powerType] or (Public(token) and PowerBarColor[token])
        if type(entry) == "table" and type(entry.r) == "number"
            and type(entry.g) == "number" and type(entry.b) == "number" then
            color = {entry.r, entry.g, entry.b}
        end
    end
    return true, value, maximum, readable, color, powerType
end

local function ResetPowerFeedback()
    lastPower, lastMaximum, lastPowerType, feedbackRemaining, activeGlow = nil, nil, nil, nil, nil
    if lossFill then lossFill:Hide() end
    if gainGlow then gainGlow:Hide() end
    if lossGlow then lossGlow:Hide() end
    if protectedGainGlow then protectedGainGlow:Hide() end
    if protectedLossGlow then protectedLossGlow:Hide() end
end

local function ShowPowerChange(glow, oldValue, newValue, maximum)
    local startValue, endValue = math.min(oldValue, newValue), math.max(oldValue, newValue)
    local width = fill:GetWidth()
    glow:ClearAllPoints()
    glow:SetPoint("TOPLEFT", fill, "TOPLEFT", width * startValue / maximum, 0)
    glow:SetPoint("BOTTOMRIGHT", fill, "BOTTOMLEFT", width * endValue / maximum, 0)
    glow:SetAlpha(1)
    glow:Show()
    activeGlow = glow
    feedbackRemaining = .6
end

local function CenterCooldownText()
    if not cooldownLabel:IsShown() then return end
    local labelWidth, timerWidth, closeWidth = label:GetStringWidth(), cooldownLabel:GetStringWidth(), cooldownClose:GetStringWidth()
    if Public(labelWidth) and Public(timerWidth) and Public(closeWidth)
        and type(labelWidth) == "number" and type(timerWidth) == "number" and type(closeWidth) == "number" then
        label:ClearAllPoints()
        label:SetPoint("LEFT", fill, "CENTER", -(labelWidth + timerWidth + closeWidth) / 2, 0)
    end
end

local function UpdateCooldown(spell, text)
    if cooldownBinding then cooldownBinding:SetEnabled(false) end
    cooldownLabel:Hide()
    cooldownClose:Hide()
    label:ClearAllPoints()
    label:SetPoint("CENTER")
    if not spell then return false end

    local duration
    if C_Spell and C_Spell.GetSpellCooldown and C_Spell.GetSpellCooldownDuration then
        local ok, info = pcall(C_Spell.GetSpellCooldown, spell)
        if not ok or not info or not Public(info.isActive) or info.isActive ~= true
            or not Public(info.isOnGCD) or info.isOnGCD == true then return false end
        local durationOK
        durationOK, duration = pcall(C_Spell.GetSpellCooldownDuration, spell, true)
        if not durationOK then return false end
        if duration and cooldownBinding then
            cooldownBinding:SetDuration(duration)
            cooldownBinding:SetEnabled(true)
            cooldownLabel:Show()
        elseif duration and duration.GetRemainingDuration then
            local remainingOK, remaining = pcall(duration.GetRemainingDuration, duration)
            if remainingOK and Public(remaining) and type(remaining) == "number" and remaining > 0 then
                cooldownLabel:SetText(string.format("%.1fs", remaining))
                cooldownLabel:Show()
            end
        end
    elseif GetSpellCooldown then
        local ok, start, seconds, enabled, rate = pcall(GetSpellCooldown, spell)
        if not ok or not Public(start) or not Public(seconds) or not Public(enabled)
            or type(start) ~= "number" or type(seconds) ~= "number" or enabled == 0 then return false end
        local remaining = start + seconds - GetTime()
        if Public(rate) and type(rate) == "number" and rate > 0 then remaining = remaining / rate end
        if remaining <= 0 or seconds <= 1.5 then return false end
        cooldownLabel:SetText(string.format("%.1fs", remaining))
        cooldownLabel:Show()
    end
    if cooldownLabel:IsShown() then
        label:SetText(text .. " (")
        cooldownClose:Show()
        CenterCooldownText()
        return true
    end
    return false
end

local function UpdateRange()
    if not bar then return end
    if not LH_RangeDB.enabled then bar:Hide(); ResetPowerFeedback(); previousCooldownSpell = nil; wasOnCooldown = false; flashRemaining = 0; return end
    local selfTarget = UnitFlag(UnitIsUnit, "player", "target")
    local _, class = UnitClass("player")
    currentClass = class
    local attackable = UnitFlag(UnitCanAttack, "player", "target")
    local friendly = UnitFlag(UnitCanAssist, "player", "target")
    local valid = not selfTarget and UnitFlag(UnitExists, "target") == true
        and (attackable or (class == "SHAMAN" and friendly))
        and UnitFlag(UnitIsDeadOrGhost, "target") == false
    if not valid and LH_RangeDB.locked then bar:Hide(); ResetPowerFeedback(); previousCooldownSpell = nil; wasOnCooldown = false; flashRemaining = 0; return end
    local text, r, g, b, cooldownSpell = "Out of Range", 0.8, 0.12, 0.12
    if valid then
        -- Attackable targets use offensive checks even when also assistable.
        local config = ClassSpells()
        if config and config.custom and attackable then text, r, g, b, cooldownSpell = ConfiguredRange()
        elseif class == "HUNTER" then text, r, g, b, cooldownSpell = HunterRange()
        elseif class == "WARRIOR" then text, r, g, b, cooldownSpell = WarriorRange()
        elseif class ~= "SHAMAN" then
            local melee, approximate = MeleeRange()
            if melee == true then text, r, g, b = "Melee Range", .45, .45, .45
            elseif melee == false then text, r, g, b = "Out of Melee Range", .8, .12, .12
            elseif approximate then text, r, g, b = "Melee Range", .45, .45, .45
            else text, r, g, b = "Out of Range", .8, .12, .12 end
        elseif friendly and not attackable then
            if InRange(spells.heal) then text, r, g, b, cooldownSpell = spells.heal, 0.15, 0.7, 0.2, spells.heal end
        else
            local melee, approximate = MeleeRange()
            if melee then text, r, g, b = "Melee Range", .45, .45, .45
            elseif approximate then text, r, g, b = "Melee Range", .45, .45, .45
            elseif InRange(spells.earthShock) then text, r, g, b, cooldownSpell = spells.earthShock, 1, .82, 0, spells.earthShock
            elseif InRange(spells.shock) then text, r, g, b, cooldownSpell = spells.shock, 1, .82, 0, spells.shock
            elseif InRange(spells.bolt) then text, r, g, b, cooldownSpell = spells.bolt, .15, .7, .2, spells.bolt end
        end
    else text, r, g, b = "LH_Range", 0.45, 0.45, 0.45 end
    local hasPower, power, maximum, readable, powerColor, powerType
    if LH_RangeDB.powerEnabled and valid and text == "Melee Range" then
        hasPower, power, maximum, readable, powerColor, powerType = MeleePower()
    end
    if hasPower then
        label:SetFormattedText("%d", power)
        fill:SetMinMaxValues(0, maximum)
        fill:SetValue(power)
        r, g, b = powerColor[1], powerColor[2], powerColor[3]
        local sameMaximum = not Public(maximum) or lastMaximum == maximum
        local sameResource = lastPowerType == powerType and sameMaximum
        if readable then
            lossFill:Hide()
            if protectedGainGlow then protectedGainGlow:Hide() end
            if protectedLossGlow then protectedLossGlow:Hide() end
            if sameResource and lastPower ~= nil and power ~= lastPower then
                gainGlow:Hide()
                lossGlow:Hide()
                if powerType == 3 and power > lastPower then
                    feedbackRemaining, activeGlow = nil, nil
                else
                    ShowPowerChange(power > lastPower and gainGlow or lossGlow, lastPower, power, maximum)
                end
            elseif not sameResource or lastPower == nil then
                gainGlow:Hide()
                lossGlow:Hide()
                feedbackRemaining, activeGlow = nil, nil
            end
            lastPower, lastMaximum, lastPowerType = power, maximum, powerType
        else
            -- Anchor the glow to the current and interpolated bar ends. This
            -- works even when Lua cannot compare the protected power values.
            local interpolation = Enum and Enum.StatusBarInterpolation
                and Enum.StatusBarInterpolation.ExponentialEaseOut
            if interpolation and protectedGainGlow and protectedLossGlow then
                lossFill:SetMinMaxValues(0, maximum)
                if sameResource and lastPower == nil then
                    lossFill:SetValue(power, interpolation)
                else
                    lossFill:SetValue(power)
                end
                lossFill:SetAlpha(0)
                lossFill:Show()
                lossGlow:Hide()
                gainGlow:Hide()
                protectedLossGlow:Show()
                if powerType == 3 then
                    protectedGainGlow:Hide()
                else
                    protectedGainGlow:Show()
                end
                feedbackRemaining, activeGlow = nil, nil
                lastPower, lastMaximum, lastPowerType = nil,
                    Public(maximum) and maximum or nil, powerType
            else
                ResetPowerFeedback()
            end
        end
    else
        ResetPowerFeedback()
        label:SetText(text)
        fill:SetMinMaxValues(0, 1)
        fill:SetValue(1)
    end
    local selectedSpell = hasPower and nil or cooldownSpell
    local onCooldown = UpdateCooldown(selectedSpell, text)
    if selectedSpell ~= previousCooldownSpell then flashRemaining = 0
    elseif wasOnCooldown and not onCooldown then flashRemaining = .5 end
    previousCooldownSpell, wasOnCooldown = selectedSpell, onCooldown
    if onCooldown then
        r, g, b = r * .45, g * .45, b * .45
    elseif flashRemaining > 0 then
        local strength = .7 * flashRemaining / .5
        r, g, b = r + (1 - r) * strength, g + (1 - g) * strength, b + (1 - b) * strength
    end
    fill:SetStatusBarColor(r, g, b, 1)
    bar:Show()
end
local function UpdateHealth()
    if not healthBar or not UnitHealth or not UnitHealthMax then return end
    local okValue, value = pcall(UnitHealth, "player")
    local okMax, maximum = pcall(UnitHealthMax, "player")
    if not okValue or not okMax then return end
    healthBar:SetMinMaxValues(0, maximum)
    healthBar:SetValue(value)
    if healthColorCurve and UnitHealthPercent then
        local okColor, color = pcall(UnitHealthPercent, "player", true, healthColorCurve)
        if okColor and color then
            healthBar:SetStatusBarColor(color:GetRGB())
            return
        end
    end
    if Public(value) and Public(maximum) and type(value) == "number"
        and type(maximum) == "number" and maximum > 0 then
        local fraction = value / maximum
        if fraction >= .5 then healthBar:SetStatusBarColor(.15, .7, .2)
        elseif fraction >= .25 then healthBar:SetStatusBarColor(1, .5, .1)
        else healthBar:SetStatusBarColor(.8, .12, .12) end
    end
end
local function UpdateMana()
    if not manaFrame then return end
    local show = LH_RangeDB.manaEnabled
    if show and LH_RangeDB.manaDruidFormOnly and currentClass == "DRUID" then
        local ok, form = pcall(GetShapeshiftForm)
        show = ok and Public(form) and type(form) == "number" and form > 0
    end
    if not show or not UnitPower or not UnitPowerMax then manaFrame:Hide(); return end
    local okMax, maximum = pcall(UnitPowerMax, "player", 0)
    if not okMax or (Public(maximum) and (type(maximum) ~= "number" or maximum <= 0)) then
        manaFrame:Hide()
        return
    end
    manaFrame:Show()
    local okValue, value = pcall(UnitPower, "player", 0)
    if not okValue then return end
    manaBar:SetMinMaxValues(0, maximum)
    manaBar:SetValue(value)
end
local function UpdateManaSpark()
    if not manaSpark then return end
    if not LH_RangeDB.manaSparkEnabled or not manaCastEnd then
        manaSpark:Hide()
        return
    end
    local remaining = manaCastEnd - GetTime()
    if remaining <= 0 then
        manaCastEnd = nil
        manaSpark:Hide()
        return
    end
    if not manaFrame:IsShown() then manaSpark:Hide(); return end
    manaSpark:SetSize(16, manaBar:GetHeight() * 2)
    manaSpark:ClearAllPoints()
    manaSpark:SetPoint("CENTER", manaBar, "LEFT", manaBar:GetWidth() * remaining / 5, 0)
    manaSpark:Show()
end
local function CostsMana(spellID)
    if not Public(spellID) or type(spellID) ~= "number" then return false end
    local getCosts = C_Spell and C_Spell.GetSpellPowerCost or GetSpellPowerCost
    if not getCosts then return false end
    local ok, costs = pcall(getCosts, spellID)
    if not ok or not Public(costs) or type(costs) ~= "table" then return false end
    for _, info in ipairs(costs) do
        if Public(info.type) and info.type == 0
            and Public(info.cost) and type(info.cost) == "number" and info.cost > 0 then
            return true
        end
    end
    return false
end
local function StartManaSpark(spellID, costKnown)
    if not LH_RangeDB.enabled or not LH_RangeDB.manaSparkEnabled or not LH_RangeDB.manaEnabled then return end
    local ok, powerType = pcall(UnitPowerType, "player")
    if not ok or not Public(powerType) or (powerType ~= 0 and currentClass ~= "DRUID")
        or not (costKnown or CostsMana(spellID)) then return end
    manaCastEnd = GetTime() + 5
    UpdateManaSpark()
end
local function SetLocked(locked)
    StopMoving()
    FinishResize()
    LH_RangeDB.locked = locked
    bar:EnableMouse(not locked)
    handle:SetShown(not locked)
    UpdateRange()
end
local function Initialize()
    LH_RangeDB = type(LH_RangeDB) == "table" and LH_RangeDB or {}
    LH_RangeClassDB = type(LH_RangeClassDB) == "table" and LH_RangeClassDB or {}
    currentClass = select(2, UnitClass("player"))
    if LH_RangeDB.spells == nil and type(LH_RangeClassDB[currentClass]) == "table" then
        LH_RangeDB.spells = {}
        for key, value in pairs(LH_RangeClassDB[currentClass]) do LH_RangeDB.spells[key] = value end
    end
    if type(LH_RangeDB.enabled) ~= "boolean" then LH_RangeDB.enabled = true end
    if type(LH_RangeDB.healthEnabled) ~= "boolean" then LH_RangeDB.healthEnabled = true end
    if type(LH_RangeDB.manaEnabled) ~= "boolean" then LH_RangeDB.manaEnabled = false end
    if type(LH_RangeDB.manaSparkEnabled) ~= "boolean" then LH_RangeDB.manaSparkEnabled = false end
    if type(LH_RangeDB.manaDruidFormOnly) ~= "boolean" then LH_RangeDB.manaDruidFormOnly = false end
    if type(LH_RangeDB.powerEnabled) ~= "boolean" then LH_RangeDB.powerEnabled = true end
    if LH_RangeDB.locked == nil then LH_RangeDB.locked = true end
    for _, key in ipairs({"widthFactor", "heightFactor"}) do
        local value = LH_RangeDB[key]
        LH_RangeDB[key] = type(value) == "number" and math.max(0.5, math.min(2, value)) or 1
    end
    LH_LayoutProfiles:Register(ADDON_NAME, LH_RangeDB, LH_RangeDB,
        {"position", "widthFactor", "heightFactor", "locked", "enabled",
            "healthEnabled", "manaEnabled", "manaSparkEnabled", "manaDruidFormOnly", "powerEnabled"})
    bar = CreateFrame("Frame", "LH_RangeFrame", UIParent, "BackdropTemplate")
    bar:SetFrameStrata("MEDIUM")
    bar:SetMovable(true)
    bar:SetClampedToScreen(true)
    bar:RegisterForDrag("LeftButton")
    local backdrop = {bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 8,
        insets = {left = 2, right = 2, top = 2, bottom = 2}}
    bar:SetBackdrop(backdrop)
    bar:SetBackdropColor(0, 0, 0, 1)
    bar:SetBackdropBorderColor(0.65, 0.59, 0.45, 1)
    fill = CreateFrame("StatusBar", nil, bar)
    fill:SetFrameLevel(bar:GetFrameLevel() + 2)
    fill:SetPoint("TOPLEFT", 3, -3)
    fill:SetPoint("BOTTOMRIGHT", -3, 3)
    fill:SetStatusBarTexture("Interface\\AddOns\\LH_Range\\Media\\Smooth.tga")
    fill:SetMinMaxValues(0, 1)
    fill:SetValue(1)
    fill:EnableMouse(false)
    healthFrame = CreateFrame("Frame", "LH_RangeHealthFrame", bar, "BackdropTemplate")
    healthFrame:SetPoint("BOTTOMLEFT", bar, "TOPLEFT")
    healthFrame:SetPoint("BOTTOMRIGHT", bar, "TOPRIGHT")
    healthFrame:SetBackdrop(backdrop)
    healthFrame:SetBackdropColor(0, 0, 0, 1)
    healthFrame:SetBackdropBorderColor(.65, .59, .45, 1)
    healthFrame:EnableMouse(false)
    healthFrame:SetShown(LH_RangeDB.healthEnabled)
    healthBar = CreateFrame("StatusBar", "LH_RangeHealthBar", healthFrame)
    healthBar:SetFrameLevel(healthFrame:GetFrameLevel() + 2)
    healthBar:SetPoint("TOPLEFT", 3, -3)
    healthBar:SetPoint("BOTTOMRIGHT", -3, 3)
    healthBar:SetStatusBarTexture("Interface\\AddOns\\LH_Range\\Media\\Smooth.tga")
    healthBar:SetMinMaxValues(0, 1)
    healthBar:SetValue(1)
    healthBar:SetStatusBarColor(.15, .7, .2)
    healthBar:EnableMouse(false)
    manaFrame = CreateFrame("Frame", "LH_RangeManaFrame", bar, "BackdropTemplate")
    manaFrame:SetPoint("TOPLEFT", bar, "BOTTOMLEFT")
    manaFrame:SetPoint("TOPRIGHT", bar, "BOTTOMRIGHT")
    manaFrame:SetBackdrop(backdrop)
    manaFrame:SetBackdropColor(0, 0, 0, 1)
    manaFrame:SetBackdropBorderColor(.65, .59, .45, 1)
    manaFrame:EnableMouse(false)
    manaBar = CreateFrame("StatusBar", "LH_RangeManaBar", manaFrame)
    manaBar:SetFrameLevel(manaFrame:GetFrameLevel() + 2)
    manaBar:SetPoint("TOPLEFT", 3, -3)
    manaBar:SetPoint("BOTTOMRIGHT", -3, 3)
    manaBar:SetStatusBarTexture("Interface\\AddOns\\LH_Range\\Media\\Smooth.tga")
    manaBar:SetMinMaxValues(0, 1)
    manaBar:SetValue(1)
    manaBar:SetStatusBarColor(0, .45, 1)
    manaBar:EnableMouse(false)
    local sparkOverlay = CreateFrame("Frame", nil, manaBar)
    sparkOverlay:SetAllPoints(manaBar)
    sparkOverlay:SetFrameLevel(manaBar:GetFrameLevel() + 5)
    sparkOverlay:EnableMouse(false)
    manaSpark = sparkOverlay:CreateTexture(nil, "OVERLAY")
    manaSpark:SetTexture("Interface\\CastingBar\\UI-CastingBar-Spark")
    manaSpark:SetBlendMode("ADD")
    manaSpark:SetAlpha(.65)
    manaSpark:Hide()
    if C_CurveUtil and C_CurveUtil.CreateColorCurve and CreateColor
        and Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear then
        healthColorCurve = C_CurveUtil.CreateColorCurve()
        healthColorCurve:SetType(Enum.LuaCurveType.Linear)
        healthColorCurve:AddPoint(0, CreateColor(.8, .12, .12))
        healthColorCurve:AddPoint(.249999, CreateColor(.8, .12, .12))
        healthColorCurve:AddPoint(.25, CreateColor(1, .5, .1))
        healthColorCurve:AddPoint(.499999, CreateColor(1, .5, .1))
        healthColorCurve:AddPoint(.5, CreateColor(.15, .7, .2))
        healthColorCurve:AddPoint(1, CreateColor(.15, .7, .2))
    end
    lossFill = CreateFrame("StatusBar", nil, bar)
    lossFill:SetFrameLevel(bar:GetFrameLevel() + 1)
    lossFill:SetPoint("TOPLEFT", 3, -3)
    lossFill:SetPoint("BOTTOMRIGHT", -3, 3)
    lossFill:SetStatusBarTexture("Interface\\AddOns\\LH_Range\\Media\\Smooth.tga")
    local lossTexture = lossFill:GetStatusBarTexture()
    if lossTexture then lossTexture:SetBlendMode("ADD") end
    lossFill:SetStatusBarColor(1, .08, .04, 1)
    lossFill:SetMinMaxValues(0, 1)
    lossFill:SetValue(0)
    lossFill:EnableMouse(false)
    lossFill:Hide()
    gainGlow = fill:CreateTexture(nil, "OVERLAY")
    gainGlow:SetTexture("Interface\\Buttons\\WHITE8X8")
    gainGlow:SetVertexColor(.15, 1, .25, 1)
    gainGlow:SetBlendMode("ADD")
    gainGlow:Hide()
    lossGlow = fill:CreateTexture(nil, "OVERLAY")
    lossGlow:SetTexture("Interface\\Buttons\\WHITE8X8")
    lossGlow:SetVertexColor(1, .08, .04, 1)
    lossGlow:SetBlendMode("ADD")
    lossGlow:Hide()
    local currentTexture = fill:GetStatusBarTexture()
    if currentTexture and lossTexture then
        protectedGainGlow = fill:CreateTexture(nil, "OVERLAY")
        protectedGainGlow:SetTexture("Interface\\Buttons\\WHITE8X8")
        protectedGainGlow:SetVertexColor(.15, 1, .25, 1)
        protectedGainGlow:SetBlendMode("ADD")
        protectedGainGlow:SetPoint("TOPLEFT", lossTexture, "TOPRIGHT")
        protectedGainGlow:SetPoint("BOTTOMRIGHT", currentTexture, "BOTTOMRIGHT")
        protectedGainGlow:Hide()
        protectedLossGlow = fill:CreateTexture(nil, "OVERLAY")
        protectedLossGlow:SetTexture("Interface\\Buttons\\WHITE8X8")
        protectedLossGlow:SetVertexColor(1, .08, .04, 1)
        protectedLossGlow:SetBlendMode("ADD")
        protectedLossGlow:SetPoint("TOPLEFT", currentTexture, "TOPRIGHT")
        protectedLossGlow:SetPoint("BOTTOMRIGHT", lossTexture, "BOTTOMRIGHT")
        protectedLossGlow:Hide()
    end
    label = fill:CreateFontString(nil, "OVERLAY")
    label:SetPoint("CENTER")
    label:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 12, "OUTLINE")
    label:SetTextColor(1, 1, 1, 1)
    label:SetShadowColor(0, 0, 0, 1)
    label:SetShadowOffset(1, -1)
    cooldownLabel = fill:CreateFontString(nil, "OVERLAY")
    cooldownLabel:SetPoint("LEFT", label, "RIGHT", 0, 0)
    cooldownLabel:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 12, "OUTLINE")
    cooldownLabel:SetTextColor(1, 1, 1, 1)
    cooldownLabel:SetShadowColor(0, 0, 0, 1)
    cooldownLabel:SetShadowOffset(1, -1)
    cooldownLabel:Hide()
    cooldownClose = fill:CreateFontString(nil, "OVERLAY")
    cooldownClose:SetPoint("LEFT", cooldownLabel, "RIGHT", 0, 0)
    cooldownClose:SetFont(STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", 12, "OUTLINE")
    cooldownClose:SetTextColor(1, 1, 1, 1)
    cooldownClose:SetShadowColor(0, 0, 0, 1)
    cooldownClose:SetShadowOffset(1, -1)
    cooldownClose:SetText(")")
    cooldownClose:Hide()
    if C_DurationUtil and C_DurationUtil.CreateDurationTextBinding
        and C_StringUtil and C_StringUtil.CreateSecondsFormatter then
        local formatter = C_StringUtil.CreateSecondsFormatter()
        if Enum and Enum.SecondsFormatterAbbreviation then
            formatter:SetDefaultAbbreviation(Enum.SecondsFormatterAbbreviation.OneLetter)
        end
        cooldownBinding = C_DurationUtil.CreateDurationTextBinding()
        cooldownBinding:SetFontString(cooldownLabel)
        cooldownBinding:SetFormatter(formatter)
        cooldownBinding:SetZeroDurationText("")
        cooldownBinding:SetExpiredText("")
        cooldownBinding:SetUpdateInterval(0.1)
        cooldownBinding:SetEnabled(false)
    end
    bar:SetScript("OnDragStart", function() if not LH_RangeDB.locked and not resizing then bar:StartMoving() end end)
    bar:SetScript("OnDragStop", StopMoving)
    handle = CreateFrame("Button", "LH_RangeResizeHandle", bar)
    handle:SetSize(16, 16)
    handle:SetPoint("TOPRIGHT", bar, "BOTTOMRIGHT", 0, -4)
    handle:SetFrameLevel(bar:GetFrameLevel() + 10)
    handle:EnableMouse(true)
    local circle = handle:CreateTexture(nil, "ARTWORK")
    circle:SetAllPoints()
    circle:SetTexture("Interface\\Buttons\\UI-RadioButton")
    circle:SetTexCoord(0.25, 0.5, 0, 1)
    handle:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" or LH_RangeDB.locked then return end
        StopMoving()
        local x, y = GetCursorPosition()
        local scale = bar:GetEffectiveScale()
        local left, top = bar:GetLeft(), bar:GetTop()
        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left * scale / UIParent:GetEffectiveScale(), top * scale / UIParent:GetEffectiveScale())
        resizing = {x = x / scale, y = y / scale, width = LH_RangeDB.widthFactor, height = LH_RangeDB.heightFactor, base = StandardWidth()}
    end)
    handle:SetScript("OnMouseUp", function(_, button) if button == "LeftButton" then FinishResize() end end)
    handle:SetScript("OnHide", FinishResize)
    bar:SetScript("OnHide", function() StopMoving(); FinishResize() end)
    RefreshSpells()
    UpdateSize()
    RestorePosition()
    bar:EnableMouse(not LH_RangeDB.locked)
    handle:SetShown(not LH_RangeDB.locked)
    UpdateRange()
    UpdateHealth()
    UpdateMana()
end
local events = CreateFrame("Frame")
for _, event in ipairs({"ADDON_LOADED", "PLAYER_ENTERING_WORLD", "PLAYER_TARGET_CHANGED", "SPELLS_CHANGED", "UNIT_PET", "PET_BAR_UPDATE", "UI_SCALE_CHANGED", "DISPLAY_SIZE_CHANGED", "UNIT_POWER_UPDATE", "UNIT_POWER_FREQUENT", "UNIT_MAXPOWER", "UNIT_DISPLAYPOWER", "UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_SUCCEEDED", "UPDATE_SHAPESHIFT_FORM", "UNIT_HEALTH", "UNIT_MAXHEALTH"}) do events:RegisterEvent(event) end
events:SetScript("OnEvent", function(_, event, name, arg2, arg3, arg4)
    if event == "ADDON_LOADED" then
        if name == ADDON_NAME and not bar then Initialize() end
    elseif bar then
        if event == "UNIT_SPELLCAST_SENT" then
            if name == "player" then
                pendingManaSpellID, pendingManaSpellAt = nil, nil
                if currentClass == "DRUID" and CostsMana(arg4) then
                    pendingManaSpellID, pendingManaSpellAt = arg4, GetTime()
                end
            end
            return
        end
        if event == "UNIT_SPELLCAST_SUCCEEDED" then
            if name == "player" then
                local costKnown = Public(arg3) and arg3 == pendingManaSpellID
                    and pendingManaSpellAt and GetTime() - pendingManaSpellAt <= 10
                pendingManaSpellID, pendingManaSpellAt = nil, nil
                StartManaSpark(arg3, costKnown)
            end
            return
        end
        if event == "PLAYER_ENTERING_WORLD"
            or (event == "UNIT_DISPLAYPOWER" and name == "player" and currentClass ~= "DRUID") then
            manaCastEnd = nil
            manaSpark:Hide()
            pendingManaSpellID, pendingManaSpellAt = nil, nil
        end
        if event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" then
            if name == "player" then UpdateHealth() end
            return
        end
        if (event == "UNIT_POWER_UPDATE" or event == "UNIT_POWER_FREQUENT"
            or event == "UNIT_MAXPOWER" or event == "UNIT_DISPLAYPOWER") and name ~= "player" then return end
        if event == "UNIT_POWER_UPDATE" or event == "UNIT_POWER_FREQUENT"
            or event == "UNIT_MAXPOWER" or event == "UNIT_DISPLAYPOWER"
            or event == "UPDATE_SHAPESHIFT_FORM" then UpdateMana(); UpdateManaSpark() end
        if event == "SPELLS_CHANGED" or event == "PLAYER_ENTERING_WORLD" or event == "UNIT_PET"
            or event == "PET_BAR_UPDATE" then RefreshSpells() end
        if event == "PLAYER_TARGET_CHANGED" then warriorZone = nil; ResetPowerFeedback() end
        UpdateSize()
        UpdateRange()
        if event == "PLAYER_ENTERING_WORLD" then UpdateHealth(); UpdateMana() end
    end
end)
local elapsedTotal = 0
events:SetScript("OnUpdate", function(_, elapsed)
    if not bar or not LH_RangeDB.enabled then return end
    if manaCastEnd then UpdateManaSpark() end
    if resizing then
        if not IsMouseButtonDown("LeftButton") then FinishResize()
        else
            local x, y = GetCursorPosition()
            local scale = bar:GetEffectiveScale()
            LH_RangeDB.widthFactor = math.max(0.5, math.min(2, resizing.width + (x / scale - resizing.x) / resizing.base))
            LH_RangeDB.heightFactor = math.max(0.5, math.min(2, resizing.height + (resizing.y - y / scale) / 20))
            UpdateSize()
        end
    end
    flashRemaining = math.max(0, flashRemaining - elapsed)
    if feedbackRemaining then
        feedbackRemaining = math.max(0, feedbackRemaining - elapsed)
        if feedbackRemaining == 0 then
            activeGlow:Hide()
            feedbackRemaining, activeGlow = nil, nil
        else
            activeGlow:SetAlpha(math.min(1, feedbackRemaining / .3))
        end
    end
    elapsedTotal = elapsedTotal + elapsed
    if elapsedTotal >= 0.1 then elapsedTotal = 0; UpdateSize(); UpdateRange(); UpdateMana() end
    CenterCooldownText()
end)
SLASH_LH_RANGE1 = "/lh_range"
function Addon:GetOption(key)
    if LH_RangeDB and LH_RangeDB[key] ~= nil then return LH_RangeDB[key] end
    if key == "manaEnabled" or key == "manaSparkEnabled" or key == "manaDruidFormOnly" then return false end
    if key == "enabled" or key == "locked" or key == "healthEnabled" or key == "powerEnabled" then return true end
    return 1
end
function Addon:SetEnabled(enabled)
    if not bar then return end
    StopMoving(); FinishResize()
    LH_RangeDB.enabled = enabled == true
    if not LH_RangeDB.enabled then
        manaCastEnd, pendingManaSpellID, pendingManaSpellAt = nil, nil, nil
        manaSpark:Hide()
    end
    UpdateRange()
    if self.RefreshSettings then self:RefreshSettings() end
end
function Addon:SetHealthEnabled(enabled)
    if not healthFrame then return end
    LH_RangeDB.healthEnabled = enabled == true
    healthFrame:SetShown(LH_RangeDB.healthEnabled)
    if self.RefreshSettings then self:RefreshSettings() end
end
function Addon:SetManaEnabled(enabled)
    if not manaFrame then return end
    LH_RangeDB.manaEnabled = enabled == true
    if not LH_RangeDB.manaEnabled then
        manaCastEnd, pendingManaSpellID, pendingManaSpellAt = nil, nil, nil
    end
    UpdateMana()
    UpdateManaSpark()
    if self.RefreshSettings then self:RefreshSettings() end
end
function Addon:SetManaSparkEnabled(enabled)
    if not manaSpark then return end
    LH_RangeDB.manaSparkEnabled = enabled == true
    if not LH_RangeDB.manaSparkEnabled then
        manaCastEnd, pendingManaSpellID, pendingManaSpellAt = nil, nil, nil
    end
    UpdateManaSpark()
    if self.RefreshSettings then self:RefreshSettings() end
end
function Addon:SetManaDruidFormOnly(enabled)
    if not manaFrame then return end
    LH_RangeDB.manaDruidFormOnly = enabled == true
    UpdateMana()
    UpdateManaSpark()
    if self.RefreshSettings then self:RefreshSettings() end
end
function Addon:SetPowerEnabled(enabled)
    if not bar then return end
    LH_RangeDB.powerEnabled = enabled == true
    UpdateRange()
    if self.RefreshSettings then self:RefreshSettings() end
end
function Addon:SetSizeFactor(key, value)
    if not bar or (key ~= "widthFactor" and key ~= "heightFactor") or type(value) ~= "number" then return end
    FinishResize()
    LH_RangeDB[key] = math.max(.5, math.min(2, value))
    UpdateSize()
    if self.RefreshSettings then self:RefreshSettings() end
end

function Addon:GetClassSpells()
    local saved = LH_RangeDB and LH_RangeDB.spells
    local copy = {}
    if type(saved) == "table" then
        copy.custom = saved.custom == true
        copy.melee = saved.melee
        for _, yards in ipairs(distanceSlots) do copy[yards] = saved[yards] end
    end
    return copy
end

function Addon:GetClassSpell(key)
    local values = self:GetClassSpells()
    local _, class = UnitClass("player")
    local value = values.custom and values[key] or (defaultClassSpells[class] or {})[key]
    if type(value) == "number" then return SpellName(value) or tostring(value) end
    return value or ""
end

function Addon:SetClassSpell(key, value)
    if key ~= "melee" and key ~= 8 and key ~= 10 and key ~= 20 and key ~= 30 and key ~= 40 then return false end
    if type(value) ~= "string" then return false end
    value = value:match("^%s*(.-)%s*$")
    local _, class = UnitClass("player")
    if not class then return false end
    local saved = self:GetClassSpells()
    if not saved.custom then
        for defaultKey, id in pairs(defaultClassSpells[class] or {}) do saved[defaultKey] = id end
    end
    saved[key] = value ~= "" and (tonumber(value) or value) or nil
    saved.custom = true
    LH_RangeDB.spells = saved
    currentClass = class
    UpdateRange()
    return true
end

function Addon:SetClassSpells(values)
    if type(values) ~= "table" then return false end
    local copy = {custom = true}
    for _, key in ipairs({"melee", 8, 10, 20, 30, 40}) do
        local value = values[key]
        if value ~= nil and value ~= "" then
            if type(value) == "string" then value = value:match("^%s*(.-)%s*$") end
            if type(value) ~= "string" and type(value) ~= "number" then return false end
            if type(value) == "number" and (value < 1 or value % 1 ~= 0) then return false end
            if value ~= "" then copy[key] = tonumber(value) or value end
        end
    end
    local _, class = UnitClass("player")
    if not class then return false end
    LH_RangeDB.spells = copy
    currentClass = class
    UpdateRange()
    return true
end

function Addon:ClearClassSpells()
    LH_RangeDB.spells = {custom = false}
    UpdateRange()
    if self.RefreshSettings then self:RefreshSettings() end
end
SlashCmdList.LH_RANGE = function(message)
    if not bar then return end
    local command = (message or ""):lower():match("^%s*(.-)%s*$")
    if command == "on" or command == "off" then
        Addon:SetEnabled(command == "on")
        print(LH_RangeDB.enabled and "LH_Range: Enabled." or "LH_Range: Disabled.")
    elseif command == "lock" or command == "unlock" then
        SetLocked(command == "lock")
        print(LH_RangeDB.locked and "LH_Range: Position locked." or "LH_Range: Drag the bar to move; drag the circle to resize.")
    elseif command == "reset" then
        StopMoving(); FinishResize()
        LH_RangeDB.position = nil
        LH_RangeDB.widthFactor, LH_RangeDB.heightFactor = 1, 1
        UpdateSize(); RestorePosition(); UpdateRange()
    elseif command == "" and Addon.category then Settings.OpenToCategory(Addon.category:GetID())
    else print("LH_Range: /lh_range on | off | unlock | lock | reset") end
    if Addon.RefreshSettings then Addon:RefreshSettings() end
end
