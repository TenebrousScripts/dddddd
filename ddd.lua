local PlayerService = game:GetService("Players")
local DataStoreService = game:GetService("DataStoreService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local Modules = ReplicatedStorage.Modules
local Items = ReplicatedStorage.Items
local Blocks = Items.Blocks
local Plants = Items.Plants
local Events = ReplicatedStorage.Events

local ItemModule = require(Modules.Items)
local PlayerModule = require(Modules.Player)
local GraphicsModule = require(Modules.Graphics)

-- Using a unique versioned key to prevent legacy corruption
local DataStore = DataStoreService:GetDataStore("TestData_A12_Stable")

-- Track active saves to prevent BindToClose cutting off network operations
local SessionSavingTrack = {}

-- Converts a CFrame into a simple table of 12 numbers that can be saved to a DataStore
local function cframeToTable(cf: CFrame)
	return {cf:GetComponents()}
end

-- Converts a table of 12 numbers back into a usable Roblox CFrame object
local function tableToCFrame(tbl)
	if not tbl then return CFrame.new() end
	return CFrame.new(unpack(tbl))
end

local function saveData(p: Player)
	if not p:FindFirstChild("SavePlayerData") or p.SavePlayerData.Value ~= true then return end

	-- Lock session save tracking
	SessionSavingTrack[p.UserId] = true

	-- 1. Compile all player data into a single, clean Lua Table
	local dataPayload = {
		Leaderstats = {},
		Data = {},
		Inventory = {},
		Equipped = {}, -- Will now be saved as an ordered list/array
		Blocks = {},
		Plants = {}
	}

	-- Gather folder data safely
	for _, val in pairs(p.leaderstats:GetChildren()) do
		if val:IsA("ValueBase") then dataPayload.Leaderstats[val.Name] = val.Value end
	end
	for _, val in pairs(p.Data:GetChildren()) do
		if val:IsA("ValueBase") then dataPayload.Data[val.Name] = val.Value end
	end
	for _, val in pairs(p.Inventory:GetChildren()) do
		if val:IsA("ValueBase") then dataPayload.Inventory[val.Name] = val.Value end
	end

	-- FIXED: Gather equipped hotbar items with their slot order preserved
	for _, val in pairs(p.Equipped:GetChildren()) do
		if val:IsA("ValueBase") then 
			local index
			if val:FindFirstChild("Order") then
				index = val.Order.Value
			end
			table.insert(dataPayload.Equipped, {
				Name = val.Name,
				Slot = index, -- Using the IntValue value as the Slot index assignment
				Amount = val.Value
			})
		end
	end

	-- Gather build blocks
	for _, block in pairs(workspace.Build:GetChildren()) do
		if block:IsA("BasePart") then
			table.insert(dataPayload.Blocks, {
				Name = block.Name,
				Pos = {block.Position.X, block.Position.Y, block.Position.Z}
			})
		end
	end

	-- Gather plants
	for _, plant in pairs(workspace.Plants:GetChildren()) do
		local pos
		if plant:IsA("Model") then
			pos = plant:GetPivot().Position
		elseif plant:IsA("BasePart") then
			pos = plant.Position
		end

		if pos then
			table.insert(dataPayload.Plants, {
				Name = plant.Name,
				Pos = {pos.X, pos.Y, pos.Z}
			})
		end
	end

	-- 2. Save via UpdateAsync (Safest method for handling concurrent writes)
	local success, err = pcall(function()
		DataStore:UpdateAsync(tostring(p.UserId), function(oldData)
			return dataPayload
		end)
	end)

	if not success then
		warn("CRITICAL: Data failed to save for " .. p.Name .. ". Error: " .. tostring(err))
	end

	SessionSavingTrack[p.UserId] = nil
end

local function loadData(p: Player)
	local dataFolder = p:WaitForChild("Data")
	local inventory = p:WaitForChild("Inventory")
	local equipped = p:WaitForChild("Equipped")
	local leaderstats = p:WaitForChild("leaderstats")

	local rawData = nil
	local success, err = pcall(function()
		rawData = DataStore:GetAsync(tostring(p.UserId))
	end)

	-- Fallback/Retry Logic built-in
	if not success then
		local retries = 3
		while retries > 0 and not success do
			task.wait(2)
			success, err = pcall(function()
				rawData = DataStore:GetAsync(tostring(p.UserId))
			end)
			retries -= 1
		end
	end

	if not success then
		warn("Could not load player data after multiple retries. Booting with default session data to prevent overwriting.")
		p.SavePlayerData.Value = false 
		return false
	end

	-- If new player, rawData is nil. We skip loading and let defaults handle it.
	if rawData and type(rawData) == "table" then
		-- Load Leaderstats
		if rawData.Leaderstats then
			for name, val in pairs(rawData.Leaderstats) do
				local target = leaderstats:FindFirstChild(name)
				if target then target.Value = val end
			end
		end

		-- Load Data Folder
		if rawData.Data then
			for name, val in pairs(rawData.Data) do
				local target = dataFolder:FindFirstChild(name)
				if target then target.Value = val end
			end

			-- FIX 1: If they have data history, ensure FirstTimePlaying is explicitly marked false
			if dataFolder:FindFirstChild("FirstTimePlaying") then
				dataFolder.FirstTimePlaying.Value = false
			end
		end

		-- Load Inventory
		if rawData.Inventory then
			for name, val in pairs(rawData.Inventory) do
				local itemVal = Instance.new("IntValue")
				itemVal.Name = name
				itemVal.Value = val
				itemVal.Parent = inventory
			end
		end

		-- FIXED: Load Equipped items in exact array sequence order
		if rawData.Equipped then
			-- Sort the slots sequentially before creating objects to ensure the UI handles it cleanly
			table.sort(rawData.Equipped, function(a, b)
				return (a.Slot or 0) < (b.Slot or 0)
			end)
			
			local usedSlots = {}

			for _, itemData in ipairs(rawData.Equipped) do
				if type(itemData) == "table" and itemData.Name then
					local itemVal = Instance.new("IntValue")
					itemVal.Name = itemData.Name
					itemVal.Value = itemData.Amount
					
					if itemData.Slot then
						if not usedSlots[itemData.Slot] then
							usedSlots[itemData.Slot] = true
						else
							itemVal.Parent = inventory
							continue
						end
						
						local nVal = Instance.new("NumberValue", itemVal)
						nVal.Value = itemData.Slot
						nVal.Name = "Order"
					end
					
					itemVal.Parent = equipped
					-- Fallback backward compatibility patch for older data styles
				elseif type(itemData) == "number" then
					local itemVal = Instance.new("IntValue")
					itemVal.Name = tostring(_)
					itemVal.Value = itemData
					itemVal.Parent = equipped
				end
			end
		end

		-- Load Blocks
		if rawData.Blocks then
			workspace.Build:ClearAllChildren()
			for _, blockData in pairs(rawData.Blocks) do
				local blockName = blockData.Name
				local coords = blockData.Pos
				if Blocks:FindFirstChild(blockName) and coords then
					local block = Blocks[blockName]:Clone()
					block.Position = Vector3.new(coords[1], coords[2], coords[3])
					block.Parent = workspace.Build
				end
			end
		end

		-- Load Plants
		if rawData.Plants then
			workspace.Plants:ClearAllChildren()
			for _, plantData in pairs(rawData.Plants) do
				local plantName = plantData.Name
				local coords = plantData.Pos
				if Plants:FindFirstChild(plantName) and coords then
					local plant = Plants[plantName]:Clone()
					local targetPos = Vector3.new(coords[1], coords[2], coords[3])

					if plant:IsA("Model") then
						plant:PivotTo(CFrame.new(targetPos))
					else
						plant.Position = targetPos
					end

					local val = Instance.new("BoolValue")
					val.Name = "Grow"
					val.Value = true
					val.Parent = plant

					-- Plant is parented instantly here so it retains its positioning parameters correctly
					plant.Parent = workspace.Plants
				end
			end
		end
	end

	-- Default Starter Item Assignments (For standard progression recovery)
	if not inventory:FindFirstChild("Wooden Pickaxe") and not equipped:FindFirstChild("Wooden Pickaxe") then
		PlayerModule.GiveItem(p, "Wooden Pickaxe", 1) -- Assigns Slot index 1 natively
	end
	if not inventory:FindFirstChild("Wooden Axe") and not equipped:FindFirstChild("Wooden Axe") then
		PlayerModule.GiveItem(p, "Wooden Axe", 1)
	end
	if not inventory:FindFirstChild("Wooden Sword") and not equipped:FindFirstChild("Wooden Sword") then
		PlayerModule.GiveItem(p, "Wooden Sword", 1)
	end
	if not inventory:FindFirstChild("Workbench") and not equipped:FindFirstChild("Workbench") and not workspace.Build:FindFirstChild("Workbench") then
		PlayerModule.GiveItem(p, "Workbench", 1)
	end

	-- FIX 2: Check first time playing, give items, and immediately turn it off so it's saved as false
	if dataFolder:FindFirstChild("FirstTimePlaying") and dataFolder.FirstTimePlaying.Value then
		PlayerModule.GiveItem(p, "Wheat Seeds", 5)
		PlayerModule.GiveItem(p, "Plow", 1)
		PlayerModule.GiveItem(p, "Tree Sapling", 1)

		dataFolder.FirstTimePlaying.Value = false 
	end

	-- Teleportation Handling
	task.spawn(function()
		if not p.Character then p.CharacterAdded:Wait() end
		task.wait(1)
		GraphicsModule.CheckDirections(workspace.Build:GetChildren())

		local spawnBlock = workspace.Build:FindFirstChild("Spawn Block")
		if spawnBlock and p.Character:FindFirstChild("HumanoidRootPart") then
			p.Character.HumanoidRootPart.CFrame = spawnBlock.CFrame + Vector3.new(0, 3, 0)
		end

		if workspace:FindFirstChild("WhileLoading") then
			workspace.WhileLoading:Destroy()
		end
	end)

	return true
end

local function onJoin(p: Player)
	local data = Instance.new("Folder")
	data.Name = "Data"
	data.Parent = p

	local leaderstats = Instance.new("Folder")
	leaderstats.Name = "leaderstats"
	leaderstats.Parent = p

	local coins = Instance.new("IntValue")
	coins.Name = "Coins"
	coins.Parent = leaderstats

	local inventory = Instance.new("Folder")
	inventory.Name = "Inventory"
	inventory.Parent = p

	local equipped = Instance.new("Folder")
	equipped.Name = "Equipped"
	equipped.Parent = p

	local firstTimePlaying = Instance.new("BoolValue")
	firstTimePlaying.Name = "FirstTimePlaying"
	firstTimePlaying.Value = true
	firstTimePlaying.Parent = data

	local savePlayerData = Instance.new("BoolValue")
	savePlayerData.Name = "SavePlayerData"
	savePlayerData.Value = true
	savePlayerData.Parent = p

	-- Item cleanup handling
	local function trackFolder(folder)
		folder.ChildAdded:Connect(function(val)
			if val:IsA("IntValue") then
				local connection
				connection = val.Changed:Connect(function(newVal)
					if newVal <= 0 then
						connection:Disconnect()
						val:Destroy()
					end
				end)
			end
		end)
	end
	trackFolder(inventory)
	trackFolder(equipped)

	loadData(p)

	-- Autosave loop
	task.spawn(function()
		while p and p.Parent do
			task.wait(150)
			if p and p.Parent then
				saveData(p)
			end
		end
	end)
end

-- Initialize present players
for _, p in pairs(PlayerService:GetPlayers()) do
	task.spawn(onJoin, p)
end

PlayerService.PlayerAdded:Connect(onJoin)

PlayerService.PlayerRemoving:Connect(function(p)
	saveData(p)
end)

-- BindToClose forces game to stay open until data writes complete
game:BindToClose(function()
	for _, p in pairs(PlayerService:GetPlayers()) do
		task.spawn(saveData, p)
	end

	local startTime = os.clock()
	while next(SessionSavingTrack) ~= nil and (os.clock() - startTime) < 25 do
		task.wait(0.5)
	end
end)

Events.SaveData.Event:Connect(function(player: Player)
	saveData(player)
end)
