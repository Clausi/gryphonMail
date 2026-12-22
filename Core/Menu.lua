local _, ns = ...

-- Own dropdown and context menus, built from own frames only. Blizzard's menu system
-- (Blizzard_Menu: DropdownButton, MenuUtil) is not used: a menu opened by addon code writes to
-- Blizzard's pooled menu and menu element frames with tainted execution, and Blizzard menus that
-- reuse those frames later (e.g. the damage meter dropdowns) then fail on secret values in combat.
--
-- A menu is described by a generator(root) that fills a node on every open:
--   node:AddTitle(text)
--   node:AddDivider()
--   node:AddButton(text, onClick) -> entry; onClick(entry) returns true to keep the menu open (its
--     texts are read again), anything else closes it
--   node:AddSubmenu(text) -> node of the submenu, opened on mouseover
--   entry:SetEnabled(enabled), entry:SetTooltip(func(tooltip)), entry:SetRadio(selected)
-- text may be a function, called each time the entry is shown. Long lists scroll; only the visible
-- rows are frames, so a guild with hundreds of members stays cheap.
local Menu = {}
ns.Menu = Menu

local ROW_HEIGHT = 20
local DIVIDER_HEIGHT = 13
local MAX_LIST_HEIGHT = 20 * ROW_HEIGHT
local MIN_WIDTH = 100
-- Space between the menu background's edge and the entries, as in Blizzard's menus (inset 8 plus
-- the background reaching 10 beyond the menu frame).
local PADDING_X = 18
local PADDING_TOP = 11
local PADDING_BOTTOM = 12
local SCROLL_BAR_SPACE = 24
local MARK_SPACE = 16
local ARROW_SPACE = 20

local RADIO_ATLAS = "common-dropdown-tickradial"
local RADIO_SELECTED_ATLAS = "common-dropdown-icon-radialtick-yellow"

local Entry = {}
Entry.__index = Entry

function Entry:SetEnabled(enabled)
    self.disabled = not enabled
    return self
end

function Entry:SetTooltip(func)
    self.tooltip = func
    return self
end

function Entry:SetRadio(selected)
    self.radio = selected == true
    return self
end

function Entry:GetText()
    local text = self.text
    if type(text) == "function" then
        text = text()
    end
    return text or ""
end

local Node = {}
Node.__index = Node

local function NewNode()
    return setmetatable({ entries = {} }, Node)
end

local function AddEntry(node, kind, text)
    local entry = setmetatable({ kind = kind, text = text }, Entry)
    node.entries[#node.entries + 1] = entry
    return entry
end

function Node:AddTitle(text)
    return AddEntry(self, "title", text)
end

function Node:AddDivider()
    return AddEntry(self, "divider")
end

function Node:AddButton(text, onClick)
    local entry = AddEntry(self, "button", text)
    entry.onClick = onClick
    return entry
end

function Node:AddSubmenu(text)
    local entry = AddEntry(self, "button", text)
    entry.submenu = NewNode()
    entry.submenu.entry = entry
    return entry.submenu
end

-- The open menu: its owner, root node and one frame per level (1 = root menu).
local state = { owner = nil, root = nil, depth = 0 }
local levels = {}
local measureFrame, measure

local function IsOpen()
    return state.depth > 0
end

local function HideTooltip(row)
    if GameTooltip:IsOwned(row) then
        GameTooltip:Hide()
    end
end

-- Hides the levels deeper than depth.
local function CloseLevels(depth)
    for i = depth + 1, #levels do
        levels[i]:Hide()
    end
    state.depth = math.min(state.depth, depth)
end

function Menu.Close()
    local owner = state.owner
    CloseLevels(0)
    state.owner, state.root = nil, nil
    if owner and owner.OnMenuClosed then
        owner:OnMenuClosed()
    end
end

function Menu.IsOpenFor(owner)
    return IsOpen() and state.owner == owner
end

local OpenSubmenu

local function OnRowEnter(row)
    local level, entry = row.level, row.entry
    if not entry then
        return
    end
    if state.depth > level.depth then
        local child = levels[level.depth + 1]
        if child.node ~= entry.submenu then
            CloseLevels(level.depth)
        end
    end
    if entry.submenu and not entry.disabled and state.depth == level.depth then
        OpenSubmenu(row, entry.submenu, level.depth + 1)
    end
    if entry.tooltip then
        GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
        entry.tooltip(GameTooltip)
        GameTooltip:Show()
    end
end

local function OnRowClick(row)
    local entry = row.entry
    if not entry or entry.kind ~= "button" or entry.disabled or entry.submenu then
        return
    end
    PlaySound(SOUNDKIT.U_CHAT_SCROLL_BUTTON)
    if entry.onClick and entry.onClick(entry) == true and IsOpen() then
        Menu.Refresh()
    else
        Menu.Close()
    end
end

local function CreateRow(level)
    local row = CreateFrame("Button", nil, level.list)
    row:SetMotionScriptsWhileDisabled(true)
    row.level = level
    local highlight = row:CreateTexture(nil, "BACKGROUND")
    highlight:SetAllPoints()
    highlight:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
    highlight:SetBlendMode("ADD")
    row:SetHighlightTexture(highlight)
    row.mark = row:CreateTexture(nil, "ARTWORK")
    row.mark:SetAtlas(RADIO_ATLAS, true)
    row.mark:SetPoint("LEFT", -3, 0)
    row.markSelected = row:CreateTexture(nil, "ARTWORK", nil, 1)
    row.markSelected:SetAtlas(RADIO_SELECTED_ATLAS, true)
    row.markSelected:SetPoint("TOPLEFT", row.mark)
    row.arrow = row:CreateTexture(nil, "ARTWORK")
    row.arrow:SetTexture("Interface\\ChatFrame\\ChatFrameExpandArrow")
    row.arrow:SetSize(16, 16)
    row.arrow:SetPoint("RIGHT")
    row.divider = row:CreateTexture(nil, "ARTWORK")
    row.divider:SetTexture("Interface\\Common\\UI-TooltipDivider-Transparent")
    row.divider:SetHeight(DIVIDER_HEIGHT)
    row.divider:SetPoint("LEFT")
    row.divider:SetPoint("RIGHT")
    row.text = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    row.text:SetJustifyH("LEFT")
    row.text:SetWordWrap(false)
    row.text:SetPoint("RIGHT")
    row:SetScript("OnEnter", OnRowEnter)
    row:SetScript("OnLeave", HideTooltip)
    row:SetScript("OnClick", OnRowClick)
    return row
end

local function BindRow(row, entry, level)
    row.entry = entry
    local isDivider = entry.kind == "divider"
    row:SetHeight(isDivider and DIVIDER_HEIGHT or ROW_HEIGHT)
    row.divider:SetShown(isDivider)
    row.text:SetShown(not isDivider)
    row.arrow:SetShown(entry.submenu ~= nil)
    row.mark:SetShown(entry.radio ~= nil)
    row.markSelected:SetShown(entry.radio == true)
    row.text:SetPoint("LEFT", level.hasMarks and MARK_SPACE or 0, 0)
    row.text:SetPoint("RIGHT", entry.submenu and -ARROW_SPACE or 0, 0)
    if not isDivider then
        local font = "GameFontHighlight"
        if entry.kind == "title" then
            font = "GameFontNormal"
        elseif entry.disabled then
            font = "GameFontDisable"
        end
        row.text:SetFontObject(font)
        row.text:SetText(entry:GetText())
    end
    row:SetEnabled(entry.kind == "button" and not entry.disabled)
end

-- Shows the rows of the entries in the visible part of the list.
local function UpdateRows(level)
    local scroll = level.scrollFrame:GetVerticalScroll()
    local bottom = scroll + level.listHeight
    local entries, offsets = level.node.entries, level.offsets
    local used = 0
    for i = 1, #entries do
        local top = offsets[i]
        if top >= bottom then
            break
        end
        if top + offsets.heights[i] > scroll then
            used = used + 1
            local row = level.rows[used]
            if not row then
                row = CreateRow(level)
                level.rows[used] = row
            end
            BindRow(row, entries[i], level)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 0, -top)
            row:SetPoint("RIGHT", level.list)
            row:Show()
        end
    end
    for i = used + 1, #level.rows do
        level.rows[i]:Hide()
        level.rows[i].entry = nil
    end
end

local function GetLevel(depth)
    local level = levels[depth]
    if level then
        return level
    end
    level = CreateFrame("Frame", nil, UIParent)
    level.depth = depth
    level:SetFrameStrata("FULLSCREEN_DIALOG")
    level:SetFrameLevel(10 + depth * 10)
    level:SetClampedToScreen(true)
    -- Clicks on the menu do not reach the frames below it.
    level:EnableMouse(true)
    level:Hide()
    -- As in Blizzard's menus: slightly translucent, frames below show through a little.
    local background = level:CreateTexture(nil, "BACKGROUND")
    background:SetAtlas("common-dropdown-bg")
    background:SetAllPoints()
    background:SetAlpha(0.925)

    level.scrollFrame = CreateFrame("ScrollFrame", nil, level, "ScrollFrameTemplate")
    level.scrollFrame:SetPoint("TOPLEFT", PADDING_X, -PADDING_TOP)
    -- Shown by Layout: with a scaled menu, rounding can leave a tiny scroll range on a list that fits.
    level.scrollFrame.ScrollBar:SetHideIfUnscrollable(false)
    level.list = CreateFrame("Frame", nil, level.scrollFrame)
    level.list:SetSize(1, 1)
    level.scrollFrame:SetScrollChild(level.list)
    level.scrollFrame:HookScript("OnVerticalScroll", function()
        CloseLevels(depth)
        UpdateRows(level)
    end)
    level.rows = {}

    if depth == 1 then
        -- A click outside the menu and its owner closes it; a click on the owner toggles it there.
        level:SetScript("OnEvent", function()
            for i = 1, state.depth do
                if levels[i]:IsMouseOver() then
                    return
                end
            end
            if not (state.owner and state.owner:IsMouseOver()) then
                Menu.Close()
            end
        end)
        level:SetScript("OnShow", function(frame)
            frame:RegisterEvent("GLOBAL_MOUSE_DOWN")
        end)
        level:SetScript("OnHide", function(frame)
            frame:UnregisterEvent("GLOBAL_MOUSE_DOWN")
            -- Only a tooltip of a menu row.
            local owner = GameTooltip:GetOwner()
            if owner and owner.level and levels[owner.level.depth] == owner.level then
                GameTooltip:Hide()
            end
        end)
    end
    levels[depth] = level
    return level
end

local function MeasureText(entry, font)
    if not measure then
        measureFrame = CreateFrame("Frame")
        measureFrame:Hide()
        measure = measureFrame:CreateFontString(nil, "ARTWORK")
    end
    measure:SetFontObject(font)
    measure:SetText(entry:GetText())
    return measure:GetUnboundedStringWidth()
end

-- Sizes the level to its entries: widest text, row offsets and a scroll bar for long lists.
local function Layout(level, keepScroll)
    local entries = level.node.entries
    local offsets = { heights = {} }
    local hasMarks, hasArrows, textWidth, height = false, false, 0, 0
    for i, entry in ipairs(entries) do
        local rowHeight = entry.kind == "divider" and DIVIDER_HEIGHT or ROW_HEIGHT
        offsets[i], offsets.heights[i] = height, rowHeight
        height = height + rowHeight
        if entry.kind ~= "divider" then
            hasMarks = hasMarks or entry.radio ~= nil
            hasArrows = hasArrows or entry.submenu ~= nil
            textWidth = math.max(textWidth, MeasureText(entry, entry.kind == "title" and "GameFontNormal"
                or "GameFontHighlight"))
        end
    end
    level.offsets, level.hasMarks = offsets, hasMarks

    local width = math.ceil(textWidth) + (hasMarks and MARK_SPACE or 0) + (hasArrows and ARROW_SPACE or 0)
    width = math.max(width, MIN_WIDTH)
    local listHeight = math.min(height, MAX_LIST_HEIGHT)
    local scrolls = height > MAX_LIST_HEIGHT
    level.listHeight = listHeight
    level.list:SetSize(width, math.max(height, 1))
    level.scrollFrame:SetSize(width, listHeight)
    level.scrollFrame.ScrollBar:SetShown(scrolls)
    level.scrollFrame:EnableMouseWheel(scrolls)
    if not keepScroll or not scrolls then
        level.scrollFrame:SetVerticalScroll(0)
    end
    level:SetSize(width + 2 * PADDING_X + (scrolls and SCROLL_BAR_SPACE or 0),
        listHeight + PADDING_TOP + PADDING_BOTTOM)
    UpdateRows(level)
end

local function ShowLevel(node, depth, scale, setPoint)
    local level = GetLevel(depth)
    level.node = node
    level:SetScale(scale)
    Layout(level)
    level:ClearAllPoints()
    setPoint(level)
    level:Show()
    state.depth = depth
    return level
end

function OpenSubmenu(row, node, depth)
    if #node.entries == 0 then
        return
    end
    ShowLevel(node, depth, levels[1]:GetScale(), function(level)
        -- The submenu's first row next to the row, its border next to the parent's border.
        level:SetPoint("TOPLEFT", row, "TOPRIGHT", PADDING_X, PADDING_TOP)
    end)
end

-- Reads the texts and states of all open levels again (e.g. after an entry changed counts).
function Menu.Refresh()
    for i = 1, state.depth do
        Layout(levels[i], true)
    end
end

local hookedOwners = setmetatable({}, { __mode = "k" })

-- Opens the menu that generator(root) describes, replacing an open one. anchor(frame) places the
-- root menu; without it the menu opens at the cursor. The menu closes when the owner hides.
function Menu.Open(owner, generator, anchor)
    Menu.Close()
    local root = NewNode()
    generator(root)
    if #root.entries == 0 then
        return
    end
    if not hookedOwners[owner] then
        hookedOwners[owner] = true
        owner:HookScript("OnHide", function()
            if state.owner == owner then
                Menu.Close()
            end
        end)
    end
    state.owner, state.root = owner, root
    -- The owner's window may be scaled differently from UIParent.
    local scale = owner:GetEffectiveScale() / UIParent:GetEffectiveScale()
    ShowLevel(root, 1, scale, anchor or function(level)
        local x, y = GetCursorPosition()
        local effectiveScale = level:GetEffectiveScale()
        level:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x / effectiveScale, y / effectiveScale)
    end)
    if owner.OnMenuOpened then
        owner:OnMenuOpened()
    end
end

-- Opens the menu below the owner, or closes it if it is open there.
function Menu.Toggle(owner, generator)
    if Menu.IsOpenFor(owner) then
        Menu.Close()
        return
    end
    Menu.Open(owner, generator, function(level)
        level:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", owner.menuOffsetX or 0, owner.menuOffsetY or 0)
    end)
end

-- Button state atlases, the same as Blizzard's dropdown templates use.
local ARROW_ATLAS = {
    normal = "common-dropdown-a-button",
    over = "common-dropdown-a-button-hover",
    down = "common-dropdown-a-button-pressed",
    downOver = "common-dropdown-a-button-pressedhover",
    open = "common-dropdown-a-button-open",
}
local FILTER_ATLAS = {
    normal = "common-dropdown-b-button",
    over = "common-dropdown-b-button-hover",
    down = "common-dropdown-b-button-pressed",
    downOver = "common-dropdown-b-button-pressedhover",
    open = "common-dropdown-b-button-open",
}

local function SetupButtonStates(button, texture, atlases)
    local over, down = false, false
    local function Update()
        local atlas = atlases.normal
        if down and over then
            atlas = atlases.downOver
        elseif over then
            atlas = atlases.over
        elseif down then
            atlas = atlases.down
        elseif Menu.IsOpenFor(button) then
            atlas = atlases.open
        end
        texture:SetAtlas(atlas, true)
    end
    button:HookScript("OnEnter", function()
        over = true
        Update()
    end)
    button:HookScript("OnLeave", function()
        over = false
        Update()
    end)
    button:HookScript("OnMouseDown", function()
        down = true
        Update()
    end)
    button:HookScript("OnMouseUp", function()
        down = false
        Update()
    end)
    button.OnMenuOpened = Update
    button.OnMenuClosed = Update
    Update()
end

-- Arrow button that toggles the menu of generator below it (looks like WowStyle1ArrowDropdownTemplate).
function Menu.CreateArrowButton(parent, name, generator)
    local button = CreateFrame("Button", name, parent)
    button:SetSize(25, 25)
    local arrow = button:CreateTexture(nil, "OVERLAY")
    arrow:SetPoint("CENTER", 0, -2)
    SetupButtonStates(button, arrow, ARROW_ATLAS)
    button:SetScript("OnClick", function(self)
        Menu.Toggle(self, generator)
    end)
    return button
end

-- "Filter" button with a reset button in its corner (looks like WowStyle1FilterDropdownTemplate).
-- isDefault() hides the reset button, reset() runs when it is clicked. Call button:UpdateReset()
-- after the filter changed.
function Menu.CreateFilterButton(parent, name, generator, isDefault, reset)
    local button = CreateFrame("Button", name, parent)
    button:SetSize(135, 18)
    button.menuOffsetX, button.menuOffsetY = 6, 2
    local background = button:CreateTexture(nil, "BACKGROUND")
    background:SetPoint("TOPLEFT", -4, 4)
    background:SetPoint("BOTTOMRIGHT", 4, -4)
    SetupButtonStates(button, background, FILTER_ATLAS)
    local text = button:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    text:SetPoint("CENTER")
    text:SetText(FILTER)
    button.Text = text

    local resetButton = CreateFrame("Button", nil, button, "UIResetButtonTemplate")
    resetButton:SetPoint("CENTER", button, "TOPRIGHT", -3, 0)
    resetButton:Hide()
    resetButton:SetScript("OnClick", function(self)
        reset()
        self:Hide()
        PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
    end)
    function button:UpdateReset()
        resetButton:SetShown(not isDefault())
    end
    button:HookScript("OnShow", button.UpdateReset)

    button:SetScript("OnClick", function(self)
        Menu.Toggle(self, generator)
    end)
    return button
end
