Zones = {}

local registered = {}
local props = {}
local blips = {}

local KIND_COLOUR = {
    tuning  = { 255, 166, 41 },
    repair  = { 77, 159, 255 },
    counter = { 55, 211, 153 },
    storage = { 169, 139, 255 },
    laptop  = { 255, 196, 107 },
    bench   = { 255, 213, 79 },
    duty    = { 47, 224, 189 },
    dyno    = { 109, 224, 255 },
    station = { 96, 165, 250 },
}

Zones.Colour = KIND_COLOUR

-- Is this spot inside the shop? A shop with no boundary drawn answers yes to
-- everywhere, which is how every shop built before boundaries existed behaves.
function Zones.InShop(shop, coords)
    if not shop then return false end
    if not Util.HasArea(shop.area) then return true end

    return Util.InsideArea(coords, shop.area)
end

function Zones.ShopAt(coords)
    for _, shop in ipairs(XSM.shops or {}) do
        if Util.HasArea(shop.area) and Util.InsideArea(coords, shop.area) then
            return shop
        end
    end

    return nil
end

-- Whether a spot is stood on one of the shop's points of a given kind. The
-- dyno uses it: a dyno run belongs on a dyno bay, not wherever you happen to
-- have parked.
function Zones.OnPoint(shop, kind, coords)
    for _, point in ipairs(shop and shop.points or {}) do
        if Util.KindMatches(kind, point.kind) then
            local distance = #(coords - vector3(point.coords.x, point.coords.y, point.coords.z))
            if distance <= (point.radius or 3.0) then return point end
        end
    end

    return nil
end

local function jobMatches(shop)
    if shop.kind ~= 'owned' then return true end

    local job, onDuty = Framework.GetJob()
    if job ~= shop.job then return false end
    if Config.Jobs.requireDuty and not onDuty then return false end

    return true
end

Zones.JobMatches = jobMatches

-- A bay is where a customer says what they want doing, so anyone can stand on
-- one. What comes out of it is a work order for the shop, never work done.
local function canUseBay()
    return true
end

Zones.CanUseBay = canUseBay

local function clearProps()
    for _, entity in pairs(props) do
        if DoesEntityExist(entity) then DeleteEntity(entity) end
    end
    props = {}
end

local function clearBlips()
    for _, blip in pairs(blips) do
        if DoesBlipExist(blip) then RemoveBlip(blip) end
    end
    blips = {}
end

local function spawnLaptop(shop, point)
    if not Config.Desk.spawnProp then return end

    local model = joaat(Config.Desk.prop)
    if not IsModelInCdimage(model) then return end

    lib.requestModel(model, 8000)

    local entity = CreateObject(model, point.coords.x, point.coords.y, point.coords.z, false, false, false)
    SetEntityHeading(entity, point.heading or 0.0)
    FreezeEntityPosition(entity, true)
    SetEntityAsMissionEntity(entity, true, true)
    SetModelAsNoLongerNeeded(model)

    props[point.id] = entity

    Target.AddEntity(('xsmech_laptop_%s'):format(point.id), entity, {
        {
            id = 'open',
            label = 'Use the laptop',
            icon = 'fa-solid fa-laptop',
            distance = Config.Desk.useDistance,
            canInteract = function() return jobMatches(shop) end,
            action = function() XSM.Open('desk', shop.id) end,
        },
    })
end

local function tuneOption(shop, point)
    return {
        id = 'tune',
        label = 'Work on a vehicle',
        icon = 'fa-solid fa-screwdriver-wrench',
        canInteract = function() return canUseBay(shop) end,
        action = function()
            -- Whatever is sat on the bay is what this is about, so it is
            -- connected before the panel opens rather than waiting to be
            -- asked for.
            local connected, why = XSM.ConnectAt(point.coords, (point.radius or 5.0) + 2.0)

            -- A mechanic gets the tablet either way: they may be coming to
            -- look at an invoice rather than at a car.
            if jobMatches(shop) then
                XSM.Open('tablet', shop.id)
                return
            end

            if not connected then
                XSM.Notify(why or 'Drive your vehicle onto the bay first.', 'error')
                return
            end

            XSM.Open('bay', shop.id)
        end,
    }
end

local function repairOption(shop, point)
    return {
        id = 'repair',
        label = 'Repair a vehicle',
        icon = 'fa-solid fa-wrench',
        canInteract = function() return jobMatches(shop) end,
        action = function() Repair.AtBay(shop, point) end,
    }
end

local function optionsFor(shop, point)
    if point.kind == 'tuning' then
        if not Config.Repair.bay.enabled then return { tuneOption(shop, point) } end
        return { tuneOption(shop, point), repairOption(shop, point) }
    end

    if point.kind == 'repair' then
        if not Config.Repair.bay.enabled then return { tuneOption(shop, point) } end
        return { tuneOption(shop, point), repairOption(shop, point) }
    end

    if point.kind == 'storage' then
        return { {
            id = 'stash',
            label = 'Storage',
            icon = 'fa-solid fa-warehouse',
            canInteract = function() return jobMatches(shop) end,
            action = function()
                Inventory.OpenStash(('xsmech_%s_%s'):format(shop.id, point.id), shop.name .. ' storage', 60, 200000)
            end,
        } }
    end

    if point.kind == 'dyno' then
        return { {
            id = 'dyno',
            label = 'Use the dyno',
            icon = 'fa-solid fa-gauge-high',
            canInteract = function() return jobMatches(shop) end,
            action = function()
                XSM.ConnectAt(point.coords, (point.radius or 5.0) + 2.0)
                XSM.Open('tablet', shop.id)
                XSM.Show('dyno')
            end,
        } }
    end

    if point.kind == 'bench' then
        if not Config.Crafting.enabled then return {} end

        return { {
            id = 'craft',
            label = 'Crafting bench',
            icon = 'fa-solid fa-hammer',
            distance = Config.Crafting.useDistance,
            canInteract = function() return jobMatches(shop) end,
            action = function() Craft.Open(shop, point) end,
        } }
    end

    if point.kind == 'duty' then
        return { {
            id = 'duty',
            label = 'Clock in or out',
            icon = 'fa-solid fa-user-clock',
            text = function()
                local _, onDuty = Framework.GetJob()
                return onDuty and 'Clock out' or 'Clock in'
            end,
            canInteract = function()
                local job = Framework.GetJob()
                return job == shop.job
            end,
            action = function() TriggerServerEvent('XS-Mechanic:server:duty', shop.id) end,
        } }
    end

    return {}
end

--[[ What a customer should never see.

     A shop's storage, its laptop, its bench and its clock-on point are for
     staff. Registering them for everybody and then refusing the interaction
     still puts a marker in the world for anyone walking past, which reads as a
     shop full of things they are not allowed to touch. They are not registered
     at all unless the player works there. ]]
local STAFF_ONLY = {
    storage = true,
    laptop = true,
    bench = true,
    duty = true,
    dyno = true,
}

local function visibleTo(shop, point)
    if not STAFF_ONLY[point.kind] then return true end

    -- Clocking on is the one thing you need before you are on duty, so it only
    -- wants the job rather than the job and a shift.
    if point.kind == 'duty' then
        local job = Framework.GetJob()
        return job == shop.job
    end

    return jobMatches(shop)
end

local builtFor = nil

local function jobKey()
    local job, onDuty = Framework.GetJob()
    return ('%s|%s'):format(job or '', tostring(onDuty))
end

local function buildPoint(shop, point, hidden)
    if not visibleTo(shop, point) then
        hidden[#hidden + 1] = ('%s in %s (needs job "%s")'):format(point.kind, shop.name or shop.id, shop.job or '')
        return
    end

    if point.kind == 'laptop' then
        spawnLaptop(shop, point)
        return
    end

    local options = optionsFor(shop, point)
    if #options == 0 then return end

    local id = ('xsmech_%s_%s'):format(shop.id, point.id)

    Target.AddSphere(id, point.coords, point.radius or 2.5, options)
    registered[id] = { shop = shop, point = point, options = options }
end

function Zones.Rebuild()
    builtFor = jobKey()
    Target.Clear()
    clearProps()
    clearBlips()
    registered = {}

    local hidden = {}

    for _, shop in ipairs(XSM.shops or {}) do
        -- A service station is on the map for the jobs that use it and nobody else.
        local listed = shop.kind ~= 'station' or Stations.CanUse(shop)

        if listed and shop.blip and shop.blip.enabled and shop.bounds then
            local blip = AddBlipForCoord(shop.bounds.x, shop.bounds.y, shop.bounds.z)
            SetBlipSprite(blip, shop.blip.sprite or 446)
            SetBlipColour(blip, shop.blip.colour or 47)
            SetBlipScale(blip, shop.blip.scale or 0.7)
            SetBlipAsShortRange(blip, true)
            BeginTextCommandSetBlipName('STRING')
            AddTextComponentSubstringPlayerName(shop.name)
            EndTextCommandSetBlipName(blip)
            blips[shop.id] = blip
        end

        -- One point at a time. A laptop model that does not stream in inside
        -- lib.requestModel's timeout throws, and that used to end the loop —
        -- every point after it, in every shop, went unbuilt with no sign why.
        for _, point in ipairs(shop.points or {}) do
            local ok, err = pcall(buildPoint, shop, point, hidden)

            if not ok then
                print(('^1[XS-Mechanic]^0 %s point in %s was not built: %s'):format(
                    tostring(point.kind), tostring(shop.name or shop.id), tostring(err)))
            end
        end
    end

    -- Staff points are only registered for the shop's job, so an admin who
    -- places one without that job sees nothing there. Say so.
    if Config.Debug and #hidden > 0 then
        print(('[XS-Mechanic] %d staff point(s) not shown — your job is "%s": %s'):format(
            #hidden, tostring(Framework.GetJob() or 'none'), table.concat(hidden, ', ')))
    end
end

local KEYS = { { code = 38, name = 'E' }, { code = 47, name = 'G' } }

local function usable(options)
    local out = {}
    for _, option in ipairs(options or {}) do
        if not option.canInteract or option.canInteract() then out[#out + 1] = option end
    end
    return out
end

local function textOf(option)
    return option.text and option.text() or option.label
end

local function menu(options)
    local entries = {}
    for _, option in ipairs(options) do
        entries[#entries + 1] = { title = textOf(option), icon = option.icon and option.icon:gsub('^fa%-solid fa%-', '') or nil, onSelect = option.action }
    end
    lib.registerContext({ id = 'xsmech_point', title = 'Mechanic', options = entries })
    lib.showContext('xsmech_point')
end

CreateThread(function()
    local shown = nil

    while true do
        local wait = 800
        local fallbacks = Target.Fallbacks()
        local text = nil

        if next(fallbacks) and not IsNuiFocused() then
            local coords = GetEntityCoords(cache.ped)
            local nearest, nearestDist

            for id, zone in pairs(fallbacks) do
                if zone.entity and DoesEntityExist(zone.entity) then zone.coords = GetEntityCoords(zone.entity) end

                if zone.coords then
                    local dist = #(coords - vector3(zone.coords.x, zone.coords.y, zone.coords.z))

                    if dist < 18.0 then
                        wait = 0
                        local entry = registered[id]
                        local colour = entry and KIND_COLOUR[entry.point.kind] or { 255, 166, 41 }

                        DrawMarker(21, zone.coords.x, zone.coords.y, zone.coords.z + 0.9,
                            0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.35, 0.35, 0.35,
                            colour[1], colour[2], colour[3], 140, true, false, 2, false)

                        if dist < (zone.radius or 2.5) and (not nearestDist or dist < nearestDist) then
                            nearest, nearestDist = id, dist
                        end
                    end
                end
            end

            local options = nearest and usable(fallbacks[nearest].options) or {}

            if #options > #KEYS then
                text = ('[E] %s'):format(fallbacks[nearest].label or 'Options')
                if IsControlJustPressed(0, KEYS[1].code) then
                    lib.hideTextUI()
                    shown = nil
                    menu(options)
                end
            elseif #options > 0 then
                local parts = {}
                for index, option in ipairs(options) do
                    parts[#parts + 1] = ('[%s] %s'):format(KEYS[index].name, textOf(option))
                end
                text = table.concat(parts, '   ')

                for index, option in ipairs(options) do
                    if IsControlJustPressed(0, KEYS[index].code) then
                        lib.hideTextUI()
                        shown = nil
                        text = nil
                        option.action()
                        break
                    end
                end
            end
        end

        if text ~= shown then
            if text then lib.showTextUI(text, { position = 'left-center' }) else lib.hideTextUI() end
            shown = text
        end

        Wait(wait)
    end
end)

-- Getting the job, losing it or clocking on changes which points belong to
-- you, and nothing tells the zones that. Polling the job is cheaper than
-- knowing every framework's event name.
CreateThread(function()
    while true do
        Wait(4000)

        local now = jobKey()
        if now ~= builtFor then Zones.Rebuild() end
    end
end)

RegisterNetEvent('XS-Mechanic:client:duty', function()
    SetTimeout(600, Zones.Rebuild)
end)

RegisterNetEvent('QBCore:Client:SetDuty', function()
    SetTimeout(600, Zones.Rebuild)
end)

-- Config.Debug draws every shop's boundary on the ground. Drawing a shape you
-- cannot see is how a boundary ends up two metres short of the door.
CreateThread(function()
    while true do
        local wait = 1000

        if Config.Debug then
            local coords = GetEntityCoords(cache.ped)

            for _, shop in ipairs(XSM.shops or {}) do
                local area = shop.area

                if Util.HasArea(area) then
                    local centre = Util.AreaCentre(area)

                    if centre and #(coords - vector3(centre.x, centre.y, centre.z)) < 120.0 then
                        wait = 0
                        local inside = Util.InsideArea(coords, area)
                        local r, g, b = 47, 224, 189
                        if not inside then r, g, b = 255, 166, 41 end

                        local corners = area.points

                        for index, corner in ipairs(corners) do
                            local next_ = corners[index + 1] or corners[1]

                            DrawLine(corner.x, corner.y, corner.z, next_.x, next_.y, next_.z, r, g, b, 200)
                            DrawLine(corner.x, corner.y, corner.z, corner.x, corner.y, corner.z + 3.0, r, g, b, 120)
                        end
                    end
                end
            end
        end

        Wait(wait)
    end
end)

AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then return end
    clearProps()
    clearBlips()
end)
