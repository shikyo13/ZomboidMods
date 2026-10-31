if BHZDefaultsUILoaded then return end
BHZDefaultsUILoaded = true

-- Adds a manual Restore Recommended Gameplay Defaults button to the native
-- single-player and admin sandbox screens. Defaults are never applied or
-- prompted automatically.

if isServer() and not isClient() then return end

local GAMEPLAY_DEFAULTS = {
    { key = "BaseDamage", value = 5.0 },
    { key = "VehicleBaseDamage", value = 5.0 },
    { key = "DamageMode", value = 5 },
    { key = "MetalMultiplier", value = 1.25 },
    { key = "MetalHeavyMultiplier", value = 1.4 },
    { key = "LightSpikeMultiplier", value = 1.5 },
    { key = "HeavySpikeMultiplier", value = 1.75 },
    { key = "ReinforcedMultiplier", value = 2.0 },
    { key = "BloodEffects", value = true },
    { key = "ScaleByToughness", value = false },
}

local function setRecommendedGameplayControls(ui)
    for _, option in ipairs(GAMEPLAY_DEFAULTS) do
        local control = ui.controls and
            ui.controls["BarricadesHurtZombies." .. option.key]
        if control then
            if option.key == "BloodEffects" or option.key == "ScaleByToughness" then
                control.selected[1] = option.value
            elseif option.key == "DamageMode" then
                control.selected = option.value
            else
                control:setText(tostring(option.value))
            end
        end
    end

    print("[BHZDefaults] recommended gameplay defaults staged; use the native Apply button to save")
end

local function addSandboxDefaultsButton(ui, page, panel)
    if not panel or panel.bhzDefaultsButton or not panel.controls or
        not panel.controls["BarricadesHurtZombies.BaseDamage"] then
        return panel
    end

    local spacing = 10
    local buttonHeight = getTextManager():getFontHeight(UIFont.Small) + 6
    local offset = buttonHeight + spacing
    local contentBottom = 0

    for _, setting in ipairs(page.settings or {}) do
        local label = panel.labels and panel.labels[setting.name]
        local control = panel.controls[setting.name]
        if label then
            label:setY(label:getY() + offset)
            contentBottom = math.max(contentBottom, label:getBottom())
        end
        if control then
            control:setY(control:getY() + offset)
            contentBottom = math.max(contentBottom, control:getBottom())
        end
    end

    local buttonWidth = math.min(320, panel:getWidth() - spacing * 2)
    local button = ISButton:new(spacing, spacing, buttonWidth, buttonHeight,
        "Restore Recommended Gameplay Defaults", ui,
        setRecommendedGameplayControls)
    button.tooltip = "Sets BHZ gameplay fields to the recommended defaults. Use this screen's normal Apply or Next button to save them."
    button:initialise()
    button:instantiate()
    panel:addChild(button)
    panel:insertNewLineOfButtons(button)
    panel:setScrollHeight(math.max(contentBottom, button:getBottom()) + spacing)
    panel.bhzDefaultsButton = button

    return panel
end

local function installAdminSandboxDefaultsButton()
    if BHZAdminSandboxDefaultsButtonInstalled then return end

    local loaded, loadError = pcall(function()
        require "ISUI/AdminPanel/ISServerSandboxOptionsUI"
        require "ISUI/ISButton"
    end)
    if not loaded or not ISServerSandboxOptionsUI or
        not ISServerSandboxOptionsUI.createPanel then
        print("[BHZDefaults] admin sandbox defaults button unavailable error=" ..
            tostring(loadError))
        return
    end

    local originalCreatePanel = ISServerSandboxOptionsUI.createPanel
    BHZAdminSandboxDefaultsButtonInstalled = true

    function ISServerSandboxOptionsUI:createPanel(page)
        local panel = originalCreatePanel(self, page)
        return addSandboxDefaultsButton(self, page, panel)
    end

    -- The SP debug editor writes the Java options but does not refresh
    -- SandboxVars. BHZ reads that Lua table, so Apply otherwise leaves damage
    -- and source mode stale (and a later save can overwrite the Java values).
    local originalApply = ISServerSandboxOptionsUI.onButtonApply
    function ISServerSandboxOptionsUI:onButtonApply()
        originalApply(self)
        if not isClient() then
            local options = getSandboxOptions()
            SandboxVars.BarricadesHurtZombies = SandboxVars.BarricadesHurtZombies or {}
            local prefix = "BarricadesHurtZombies."
            for i = 0, options:getNumOptions() - 1 do
                local option = options:getOptionByIndex(i)
                local name = option:getName()
                if name:sub(1, #prefix) == prefix then
                    SandboxVars.BarricadesHurtZombies[name:sub(#prefix + 1)] = option:getValue()
                end
            end
        end
    end

    print("[BHZDefaults] admin sandbox defaults button installed")
end

local function installSinglePlayerSandboxDefaultsButton()
    if BHZSinglePlayerSandboxDefaultsButtonInstalled then return end

    local loaded, loadError = pcall(function()
        require "OptionScreens/SandboxOptions"
        require "ISUI/ISButton"
    end)
    if not loaded or not SandboxOptionsScreen or
        not SandboxOptionsScreen.createPanel then
        print("[BHZDefaults] single-player sandbox defaults button unavailable error=" ..
            tostring(loadError))
        return
    end

    local originalCreatePanel = SandboxOptionsScreen.createPanel
    BHZSinglePlayerSandboxDefaultsButtonInstalled = true

    function SandboxOptionsScreen:createPanel(page)
        local panel = originalCreatePanel(self, page)
        return addSandboxDefaultsButton(self, page, panel)
    end

    print("[BHZDefaults] single-player sandbox defaults button installed")
end

local function installSandboxDefaultsButtons()
    installAdminSandboxDefaultsButton()
    installSinglePlayerSandboxDefaultsButton()
end

installSandboxDefaultsButtons()
Events.OnGameStart.Add(installSandboxDefaultsButtons)
Events.OnMainMenuEnter.Add(installSandboxDefaultsButtons)
