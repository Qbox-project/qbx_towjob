local config = require 'config.server'
local clientConfig = require 'config.client'
local sharedConfig = require 'config.shared'
local Bail = {}
local activeJobs = {}
local completedJobs = {}
local activeTrucks = {}
local spawning = {}

local function isTowDriver(player)
    return player and player.PlayerData.job.name == 'tow'
end

local function isAllowedTowTruck(model)
    if type(model) ~= 'string' then return false end
    for allowed in pairs(clientConfig.vehicles) do
        if model:lower() == allowed:lower() then return true end
    end
    return false
end

local function getCoords(coords)
    if type(coords) ~= 'table' and type(coords) ~= 'vector3' and type(coords) ~= 'vector4' then return end
    local x = tonumber(coords.x or coords[1])
    local y = tonumber(coords.y or coords[2])
    local z = tonumber(coords.z or coords[3])
    if not x or not y or not z then return end
    return vec3(x, y, z)
end

local function getTowspot(model, coords)
    if type(model) ~= 'string' then return end
    for index, towspot in ipairs(sharedConfig.locations.towspots) do
        if model:lower() == towspot.model:lower() and #(coords - towspot.coords) <= 5.0 then
            return index, towspot
        end
    end
end

local function getJobVehicle(job)
    local vehicle = NetworkGetEntityFromNetworkId(job.netId)
    -- network ids and handles are both reused, but not as the same pair
    if vehicle == job.vehicle and DoesEntityExist(vehicle) then return vehicle end
end

local function isWreck(vehicle)
    local engine, tank = GetVehicleEngineHealth(vehicle), GetVehiclePetrolTankHealth(vehicle)
    -- a dead engine reads 0, but both values also do until a client has reported them
    return engine < 0 or tank < 0 or engine == 0 and tank > 0
end

local function isAbandoned(vehicle)
    return GetPedInVehicleSeat(vehicle, -1) == 0 and #(GetEntityCoords(vehicle) - sharedConfig.locations.vehicle.coords.xyz) > 50.0
end

RegisterNetEvent('qb-tow:server:DoBail', function(takeBail, vehInfo)
    local src = source
    local player = exports.qbx_core:GetPlayer(src)
    if not isTowDriver(player) or type(takeBail) ~= 'boolean' then return end

    local ped = GetPlayerPed(src)
    if ped == 0 or #(GetEntityCoords(ped) - sharedConfig.locations.vehicle.coords.xyz) > 8.0 then return end

    local citizenid = player.PlayerData.citizenid
    if not takeBail then
        if not Bail[citizenid] then return end
        player.Functions.AddMoney('bank', Bail[citizenid], 'tow-bail-paid')
        Bail[citizenid] = nil
        local truck = activeTrucks[citizenid] and getJobVehicle(activeTrucks[citizenid])
        if truck then DeleteEntity(truck) end
        activeTrucks[citizenid] = nil
        TriggerClientEvent('ox_lib:notify', src, {
            id = 'bail_pay',
            title = 'Job Payment',
            description = locale('success.refund_to_cash', config.bailPrice),
            showDuration = true,
            position = 'center-right',
            icon = 'check',
            iconColor = '#49c530'
        })
        return
    end

    if not isAllowedTowTruck(vehInfo) then return end

    local truck = activeTrucks[citizenid]
    if Bail[citizenid] and not truck then
        -- the deposit is paid already, only the truck is missing
        TriggerClientEvent('qb-tow:client:SpawnVehicle', src)
        return
    end
    local lastTruck = truck and getJobVehicle(truck)
    if lastTruck and not isWreck(lastTruck) and not isAbandoned(lastTruck) then
        exports.qbx_core:Notify(src, locale('error.already_rented'), 'error')
        return
    end

    local paymentMethod
    if player.PlayerData.money.cash >= config.bailPrice then
        paymentMethod = 'cash'
    elseif player.PlayerData.money.bank >= config.bailPrice then
        paymentMethod = 'bank'
    else
        TriggerClientEvent('ox_lib:notify', src, {
            id = 'tow_pay',
            title = 'Job Payment',
            description = locale('error.no_deposit', config.bailPrice),
            showDuration = true,
            position = 'center-right',
            icon = 'ban',
            iconColor = '#C53030'
        })
        return
    end

    if not player.Functions.RemoveMoney(paymentMethod, config.bailPrice, 'tow-paid-bail') then return end
    if lastTruck then DeleteEntity(lastTruck) end
    Bail[citizenid] = config.bailPrice
    activeTrucks[citizenid] = nil
    TriggerClientEvent('ox_lib:notify', src, {
        id = 'bail_pay',
        title = 'Job Payment',
        description = locale('success.paid_with_' .. paymentMethod, config.bailPrice),
        showDuration = true,
        position = 'center-right',
        icon = 'check',
        iconColor = '#49c530'
    })
    TriggerClientEvent('qb-tow:client:SpawnVehicle', src)
end)

RegisterNetEvent('qb-tow:server:11101110', function()
    local src = source
    local player = exports.qbx_core:GetPlayer(src)
    if not isTowDriver(player) then return end

    local playerPed = GetPlayerPed(src)
    if playerPed == 0 or #(GetEntityCoords(playerPed) - sharedConfig.locations.main.coords.xyz) > 6.0 then return end

    local citizenid = player.PlayerData.citizenid
    local drops = completedJobs[citizenid] or 0
    if drops < 1 then
        exports.qbx_core:Notify(src, locale('error.no_work_done'), 'error')
        return
    end

    completedJobs[citizenid] = nil
    drops = math.min(drops, 20)
    local bonus = 0
    local dropPrice = math.random(150, 170)
    if drops > 5 then
        bonus = math.ceil((dropPrice / 10) * ((3 * (drops / 5)) + 2))
    end
    local price = (dropPrice * drops) + bonus
    local payment = price - math.ceil((price / 100) * config.paymentTax)

    player.Functions.AddJobReputation(1)
    player.Functions.AddMoney('bank', payment, 'tow-salary')
    TriggerClientEvent('ox_lib:notify', src, {
        id = 'tow_pay',
        title = 'Job Payment',
        description = locale('success.you_earned', payment),
        showDuration = true,
        position = 'center-right',
        icon = 'check',
        iconColor = '#49c530'
    })
end)

lib.addCommand('npc', {help = locale('info.toggle_npc')}, function(source)
    TriggerClientEvent('jobs:client:ToggleNpc', source)
end)

lib.addCommand('tow', {help = locale('info.tow')}, function(source)
    local player = exports.qbx_core:GetPlayer(source)
    if not player or player.PlayerData.job.name ~= 'tow' and player.PlayerData.job.name ~= 'mechanic' then return end
    TriggerClientEvent('qb-tow:client:TowVehicle', source)
end)

lib.callback.register('qb-tow:server:spawnVehicle', function(source, model, coords, warp)
    local player = exports.qbx_core:GetPlayer(source)
    local spawnCoords = getCoords(coords)
    if not isTowDriver(player) or not spawnCoords or spawning[source] then return end

    if warp then
        if warp ~= true or not Bail[player.PlayerData.citizenid] or not isAllowedTowTruck(model) then return end
        if #(spawnCoords - sharedConfig.locations.vehicle.coords.xyz) > 5.0 then return end
        if #(GetEntityCoords(GetPlayerPed(source)) - sharedConfig.locations.vehicle.coords.xyz) > 8.0 then return end
        local citizenid = player.PlayerData.citizenid
        if activeTrucks[citizenid] then return end

        spawning[source] = true
        local success, netId, vehicle = pcall(qbx.spawnVehicle, {model = model, spawnSource = sharedConfig.locations.vehicle.coords, warp = GetPlayerPed(source)})
        spawning[source] = nil
        local currentPlayer = exports.qbx_core:GetPlayer(source)
        local isSamePlayer = currentPlayer and currentPlayer.PlayerData.citizenid == citizenid
        if not success or not netId or not vehicle or vehicle == 0 then
            if isSamePlayer and Bail[citizenid] and currentPlayer.Functions.AddMoney('bank', Bail[citizenid], 'tow-bail-paid') then
                Bail[citizenid] = nil
                exports.qbx_core:Notify(source, locale('success.refund_to_cash', config.bailPrice), 'success')
            end
            return
        end
        if not Bail[citizenid] or not isSamePlayer then
            DeleteEntity(vehicle)
            return
        end
        activeTrucks[citizenid] = { netId = netId, vehicle = vehicle }
        return netId
    end

    local towspotIndex, towspot = getTowspot(model, spawnCoords)
    if not towspot or #(GetEntityCoords(GetPlayerPed(source)) - towspot.coords) > 60.0 then return end

    local activeJob = activeJobs[source]
    if activeJob then
        local activeVehicle = getJobVehicle(activeJob)
        if activeVehicle then
            if activeJob.expiresAt > os.time() and #(GetEntityCoords(activeVehicle) - towspot.coords) < 10.0 then return end
            DeleteEntity(activeVehicle)
        end
        activeJobs[source] = nil
    end

    spawning[source] = true
    local success, netId, vehicle = pcall(qbx.spawnVehicle, {model = towspot.model, spawnSource = towspot.coords})
    spawning[source] = nil
    if not success or not netId or netId == 0 or not vehicle or vehicle == 0 then return end
    local currentPlayer = exports.qbx_core:GetPlayer(source)
    if not isTowDriver(currentPlayer) or currentPlayer.PlayerData.citizenid ~= player.PlayerData.citizenid then
        DeleteEntity(vehicle)
        return
    end

    local tripDistance = #(towspot.coords - sharedConfig.locations.dropoff.coords)
    activeJobs[source] = {
        netId = netId,
        vehicle = vehicle,
        model = towspot.model,
        towspot = towspotIndex,
        earliestCompletion = os.time() + math.max(30, math.floor(tripDistance / 40)),
        expiresAt = os.time() + 1800,
    }
    return netId
end)

lib.callback.register('qb-tow:server:completeTow', function(source, netId)
    local player = exports.qbx_core:GetPlayer(source)
    local job = activeJobs[source]
    if not isTowDriver(player) or not job or math.type(netId) ~= 'integer' or netId ~= job.netId then return false end
    if os.time() < job.earliestCompletion or os.time() > job.expiresAt then return false end

    local vehicle = getJobVehicle(job)
    local ped = GetPlayerPed(source)
    if not vehicle or ped == 0 then return false end
    if GetEntityModel(vehicle) ~= joaat(job.model) then return false end
    if #(GetEntityCoords(vehicle) - sharedConfig.locations.vehicle.coords.xyz) > 25.0 then return false end
    if #(GetEntityCoords(ped) - sharedConfig.locations.vehicle.coords.xyz) > 40.0 then return false end

    activeJobs[source] = nil
    local citizenid = player.PlayerData.citizenid
    completedJobs[citizenid] = (completedJobs[citizenid] or 0) + 1
    DeleteEntity(vehicle)
    return true
end)

local function deleteJobVehicle(job)
    local vehicle = job and getJobVehicle(job)
    if vehicle then DeleteEntity(vehicle) end
end

---@param source number
local function endJob(source)
    deleteJobVehicle(activeJobs[source])
    activeJobs[source] = nil
end

AddEventHandler('playerDropped', function()
    endJob(source)
end)

AddEventHandler('QBCore:Server:OnPlayerUnload', endJob)

AddEventHandler('QBCore:Server:OnJobUpdate', function(source, job)
    if job.name ~= 'tow' then endJob(source) end
end)

AddEventHandler('qbx_core:server:onGroupUpdate', function(source, groupName, grade)
    if groupName ~= 'tow' or grade then return end

    Wait(1000) -- SetJob removes the old grade first and adds the new one right after
    if not isTowDriver(exports.qbx_core:GetPlayer(source)) then endJob(source) end
end)

AddEventHandler('onResourceStop', function(resource)
    if resource ~= cache.resource then return end
    for _, job in pairs(activeJobs) do
        deleteJobVehicle(job)
    end
end)
