local luaunit = require("luaunit")
local Registry = require("registry")
local Graph = require("graph")
local Serialize = require("serialize")

TestSerialize = {}

local function buildRegistry()
    local registry = Registry.new()

    registry:RegisterNodeType("fixture.trigger", {
        category = "trigger",
        pins = { { name = "out", kind = "exec", direction = "out" } },
        run = function(ctx) ctx:Fire("out") end,
    })

    registry:RegisterNodeType("fixture.add", {
        category = "pure",
        pins = {
            { name = "a", kind = "data", direction = "in", dataType = "number", default = 0 },
            { name = "b", kind = "data", direction = "in", dataType = "number", default = 0 },
            { name = "sum", kind = "data", direction = "out", dataType = "number" },
        },
        run = function(ctx)
            ctx:Out("sum", ctx:In("a") + ctx:In("b"))
        end,
    })

    registry:RegisterNodeType("fixture.action", {
        category = "action",
        pins = {
            { name = "in", kind = "exec", direction = "in", terminates = true },
            { name = "value", kind = "data", direction = "in", dataType = "number", default = 0 },
        },
        run = function() end,
    })

    registry:RegisterNodeType("fixture.coord", {
        category = "pure",
        pins = {
            { name = "pos", kind = "data", direction = "in", dataType = "coord", default = { x = 0, y = 0 } },
        },
        run = function() end,
    })

    return registry
end

function TestSerialize:setUp()
    self.registry = buildRegistry()
    self.graph = Graph.new(self.registry)
end

function TestSerialize:testSerializeProducesJsonSafeShape()
    local triggerId = self.graph:AddNode("fixture.trigger")
    local addId = self.graph:AddNode("fixture.add", { a = 2, b = 3 })
    local actionId = self.graph:AddNode("fixture.action")
    self.graph:Connect(triggerId, "out", actionId, "in")
    self.graph:Connect(addId, "sum", actionId, "value")

    local data = Serialize.Serialize(self.graph)

    luaunit.assertEquals(data.version, 1)
    luaunit.assertEquals(#data.nodes, 3)
    luaunit.assertEquals(#data.connections, 2)

    local addNodeData
    for _, nodeData in ipairs(data.nodes) do
        if nodeData.type == "fixture.add" then
            addNodeData = nodeData
        end
    end
    luaunit.assertNotIsNil(addNodeData)
    luaunit.assertEquals(addNodeData.controls.a, 2)
    luaunit.assertEquals(addNodeData.controls.b, 3)
end

function TestSerialize:testDeserializeRebuildsEquivalentGraph()
    local triggerId = self.graph:AddNode("fixture.trigger")
    local addId = self.graph:AddNode("fixture.add", { a = 2, b = 3 })
    local actionId = self.graph:AddNode("fixture.action")
    self.graph:Connect(triggerId, "out", actionId, "in")
    self.graph:Connect(addId, "sum", actionId, "value")

    local data = Serialize.Serialize(self.graph)
    local rebuilt = Serialize.Deserialize(data, buildRegistry())

    luaunit.assertEquals(#rebuilt:GetNodes(), 3)
    luaunit.assertEquals(#rebuilt:GetConnections(), 2)

    local newAddId
    for _, node in ipairs(rebuilt:GetNodes()) do
        if node.typeKey == "fixture.add" then
            newAddId = node.id
        end
    end
    luaunit.assertEquals(rebuilt:GetControl(newAddId, "a"), 2)
    luaunit.assertEquals(rebuilt:GetControl(newAddId, "b"), 3)
end

function TestSerialize:testDeserializePreservesNodeIds()
    -- Build a graph with a gap in the id sequence (a removed node) so a naive
    -- "renumber from 1" deserialize would visibly differ from the original ids.
    local triggerId = self.graph:AddNode("fixture.trigger")
    local throwaway = self.graph:AddNode("fixture.add")
    local actionId = self.graph:AddNode("fixture.action")
    self.graph:RemoveNode(throwaway)
    self.graph:Connect(triggerId, "out", actionId, "in")

    local data = Serialize.Serialize(self.graph)
    local rebuilt = Serialize.Deserialize(data, buildRegistry())

    -- Original ids survive the round-trip, so external id-keyed data stays valid.
    luaunit.assertNotIsNil(rebuilt.nodes[triggerId])
    luaunit.assertNotIsNil(rebuilt.nodes[actionId])
    luaunit.assertIsNil(rebuilt.nodes[throwaway])
    luaunit.assertEquals(rebuilt.nodes[triggerId].typeKey, "fixture.trigger")
    luaunit.assertEquals(rebuilt.nodes[actionId].typeKey, "fixture.action")

    -- A freshly added node lands above every restored id (no collision).
    local freshId = rebuilt:AddNode("fixture.add")
    luaunit.assertEquals(freshId, actionId + 1)
end

function TestSerialize:testExportImportJsonRoundTripPreservesBehavior()
    local log = {}
    local registry = buildRegistry()
    -- override fixture.action's run for this test so we can observe the pulled sum
    registry.nodeTypes["fixture.action"].run = function(ctx)
        log[#log + 1] = ctx:In("value")
    end

    local graph = Graph.new(registry)
    local triggerId = graph:AddNode("fixture.trigger")
    local addId = graph:AddNode("fixture.add", { a = 4, b = 5 })
    local actionId = graph:AddNode("fixture.action")
    graph:Connect(triggerId, "out", actionId, "in")
    graph:Connect(addId, "sum", actionId, "value")

    local exported = Serialize.ExportJSON(graph)
    luaunit.assertEquals(type(exported), "string")

    local registry2 = buildRegistry()
    registry2.nodeTypes["fixture.action"].run = function(ctx)
        log[#log + 1] = ctx:In("value")
    end
    local imported = Serialize.ImportJSON(exported, registry2)

    local triggerId2
    for _, node in ipairs(imported:GetNodes()) do
        if node.typeKey == "fixture.trigger" then
            triggerId2 = node.id
        end
    end
    imported:Fire(triggerId2)

    luaunit.assertEquals(#log, 1)
    luaunit.assertEquals(log[1], 9)
end

function TestSerialize:testDataTypeEncodeDecodeHooksAreApplied()
    local registry = buildRegistry()
    registry:RegisterDataType("coord", {
        encode = function(v) return v.x .. "," .. v.y end,
        decode = function(s)
            local x, y = s:match("(-?%d+),(-?%d+)")
            return { x = tonumber(x), y = tonumber(y) }
        end,
    })

    local graph = Graph.new(registry)
    local coordId = graph:AddNode("fixture.coord", { pos = { x = 7, y = -2 } })

    local data = Serialize.Serialize(graph)
    local encodedControl = data.nodes[1].controls.pos
    luaunit.assertEquals(encodedControl, "7,-2")

    local rebuilt = Serialize.Deserialize(data, registry)
    local rebuiltId = rebuilt:GetNodes()[1].id
    local pos = rebuilt:GetControl(rebuiltId, "pos")
    luaunit.assertEquals(pos.x, 7)
    luaunit.assertEquals(pos.y, -2)
end

function TestSerialize:testDeserializeRejectsUnknownNodeType()
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.nonexistent", controls = {} } },
        connections = {},
    }
    luaunit.assertErrorMsgContains("unknown node type", function()
        Serialize.Deserialize(data, self.registry)
    end)
end

function TestSerialize:testDeserializeRejectsConnectionToUnknownNodeId()
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.trigger", controls = {} } },
        connections = { { fromNode = 1, fromPin = "out", toNode = 999, toPin = "in" } },
    }
    luaunit.assertErrorMsgContains("unknown node id", function()
        Serialize.Deserialize(data, self.registry)
    end)
end

--- Unknown-node preservation (issue #1) --------------------------------------------------

function TestSerialize:testPlaceholderRoundTripIsLossless()
    -- fixture.ghost is not in buildRegistry(), so it deserializes as a placeholder. Serializing
    -- the result must reproduce the ON-DISK form byte-for-byte (the canonical table, key-order
    -- independent): original type key and raw controls re-emitted verbatim, wire intact.
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.trigger", controls = {} },
            { id = 2, type = "fixture.ghost", controls = { foo = "bar", n = 3 } },
        },
        connections = {
            { fromNode = 1, fromPin = "out", toNode = 2, toPin = "in" },
        },
    }

    local graph = Serialize.Deserialize(data, buildRegistry(), { onUnknown = "placeholder" })
    luaunit.assertEquals(graph.nodes[2].typeKey, "__unknown__")

    local reserialized = Serialize.Serialize(graph)
    luaunit.assertEquals(reserialized, data)
end

function TestSerialize:testKnownToUnknownWireSurvivesAsLiveConnection()
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.trigger", controls = {} },
            { id = 2, type = "fixture.ghost", controls = {} },
        },
        connections = {
            { fromNode = 1, fromPin = "out", toNode = 2, toPin = "in" },
        },
    }

    local graph = Serialize.Deserialize(data, buildRegistry(), { onUnknown = "placeholder" })
    local conns = graph:GetConnections()
    luaunit.assertEquals(#conns, 1)
    luaunit.assertEquals(conns[1].fromNode, 1)
    luaunit.assertEquals(conns[1].toNode, 2)
    luaunit.assertEquals(graph.nodes[2].typeKey, "__unknown__")
end

function TestSerialize:testPlaceholderIsInertWhenFiredInto()
    -- A known upstream trigger firing into the placeholder must dead-end there (no throw).
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.trigger", controls = {} },
            { id = 2, type = "fixture.ghost", controls = {} },
        },
        connections = {
            { fromNode = 1, fromPin = "out", toNode = 2, toPin = "in" },
        },
    }

    local graph = Serialize.Deserialize(data, buildRegistry(), { onUnknown = "placeholder" })
    graph:Fire(1)  -- must not throw

    -- The placeholder was reached (executed) but fired nothing onward.
    local sawPlaceholderExecute, sawFireFromPlaceholder = false, false
    for _, entry in ipairs(graph:GetLastTrace()) do
        if entry.type == "execute" and entry.node == 2 then sawPlaceholderExecute = true end
        if entry.type == "fire" and entry.node == 2 then sawFireFromPlaceholder = true end
    end
    luaunit.assertIsTrue(sawPlaceholderExecute)
    luaunit.assertIsFalse(sawFireFromPlaceholder)
end

function TestSerialize:testPullingFromPlaceholderYieldsNil()
    local reg = buildRegistry()
    local ran = false
    local pulled = "SENTINEL"
    reg.nodeTypes["fixture.action"].run = function(ctx)
        ran = true
        pulled = ctx:In("value")
    end

    -- The placeholder feeds action.value; even though the control is 7, the incoming wire wins
    -- and pulls from the inert placeholder -> nil, without throwing.
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.ghost", controls = {} },
            { id = 2, type = "fixture.action", controls = { value = 7 } },
        },
        connections = {
            { fromNode = 1, fromPin = "out", toNode = 2, toPin = "value" },
        },
    }

    local graph = Serialize.Deserialize(data, reg, { onUnknown = "placeholder" })
    graph:FireInput(2, "in")

    luaunit.assertIsTrue(ran)
    luaunit.assertIsNil(pulled)
end

function TestSerialize:testPlaceholderRestoresToRealNodeWhenTypeReturns()
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.trigger", controls = {} },
            { id = 2, type = "fixture.ghost", controls = { tag = 7 } },
        },
        connections = {
            { fromNode = 1, fromPin = "out", toNode = 2, toPin = "in" },
        },
    }

    -- Load while missing -> placeholder, then re-save (still lossless).
    local missing = Serialize.Deserialize(data, buildRegistry(), { onUnknown = "placeholder" })
    local saved = Serialize.Serialize(missing)

    -- The type comes back: an ordinary (default, strict) deserialize rebuilds the real node.
    local reg = buildRegistry()
    reg:RegisterNodeType("fixture.ghost", {
        category = "action",
        pins = {
            { name = "in", kind = "exec", direction = "in", terminates = true },
            { name = "tag", kind = "data", direction = "in", dataType = "number", default = 0 },
        },
        run = function() end,
    })
    local restored = Serialize.Deserialize(saved, reg)

    luaunit.assertEquals(restored.nodes[2].typeKey, "fixture.ghost")
    luaunit.assertEquals(restored:GetControl(2, "tag"), 7)
    luaunit.assertEquals(#restored:GetConnections(), 1)
end

function TestSerialize:testLenientDeserializeIsTotal()
    -- (a) an unknown type, (b) a wire to a missing pin on a known node, (c) a kind-mismatched
    -- wire between known nodes. Placeholder mode must deserialize all three without throwing;
    -- (b) and (c) are dropped, the placeholder wire (a) is kept.
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.trigger", controls = {} },
            { id = 2, type = "fixture.ghost", controls = {} },
            { id = 3, type = "fixture.add", controls = { a = 1, b = 2 } },
            { id = 4, type = "fixture.action", controls = {} },
        },
        connections = {
            { fromNode = 1, fromPin = "out", toNode = 2, toPin = "in" },           -- known -> placeholder
            { fromNode = 1, fromPin = "out", toNode = 4, toPin = "nonexistent" },  -- (b) missing pin
            { fromNode = 3, fromPin = "sum", toNode = 4, toPin = "in" },           -- (c) data -> exec
        },
    }

    local graph = Serialize.Deserialize(data, buildRegistry(), { onUnknown = "placeholder" })

    local conns = graph:GetConnections()
    luaunit.assertEquals(#conns, 1)
    luaunit.assertEquals(conns[1].toNode, 2)
end

function TestSerialize:testSkipModeDropsUnknownNodeAndItsWires()
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.trigger", controls = {} },
            { id = 2, type = "fixture.ghost", controls = {} },     -- unknown -> dropped
            { id = 3, type = "fixture.action", controls = {} },
        },
        connections = {
            { fromNode = 1, fromPin = "out", toNode = 2, toPin = "in" },  -- touches dropped node
            { fromNode = 1, fromPin = "out", toNode = 3, toPin = "in" },  -- known -> known, kept
        },
    }

    local graph = Serialize.Deserialize(data, buildRegistry(), { onUnknown = "skip" })

    luaunit.assertIsNil(graph.nodes[2])
    luaunit.assertNotIsNil(graph.nodes[1])
    luaunit.assertNotIsNil(graph.nodes[3])

    local conns = graph:GetConnections()
    luaunit.assertEquals(#conns, 1)
    luaunit.assertEquals(conns[1].toNode, 3)

    -- A dropped node's id is still reserved, so a fresh AddNode can't collide with it.
    local fresh = graph:AddNode("fixture.add")
    luaunit.assertEquals(fresh, 4)
end

function TestSerialize:testInvalidOnUnknownOptionRejected()
    luaunit.assertErrorMsgContains("onUnknown", function()
        Serialize.Deserialize({ version = 1, nodes = {}, connections = {} },
            self.registry, { onUnknown = "bogus" })
    end)
end

--- Optional node name (issue #2) ---------------------------------------------------------

function TestSerialize:testSerializeOmitsNameWhenUnset()
    local id = self.graph:AddNode("fixture.trigger")
    luaunit.assertIsNil(self.graph.nodes[id].name)
    luaunit.assertIsNil(Serialize.Serialize(self.graph).nodes[1].name)
end

function TestSerialize:testSerializeRoundTripsName()
    local id = self.graph:AddNode("fixture.trigger")
    self.graph.nodes[id].name = "Enrage callout"

    local data = Serialize.Serialize(self.graph)
    luaunit.assertEquals(data.nodes[1].name, "Enrage callout")

    local restored = Serialize.Deserialize(data, buildRegistry())
    luaunit.assertEquals(restored.nodes[id].name, "Enrage callout")
end

function TestSerialize:testClearingNameOmitsItAgain()
    local id = self.graph:AddNode("fixture.trigger")
    self.graph.nodes[id].name = "Enrage callout"
    luaunit.assertEquals(Serialize.Serialize(self.graph).nodes[1].name, "Enrage callout")

    self.graph.nodes[id].name = nil
    luaunit.assertIsNil(Serialize.Serialize(self.graph).nodes[1].name)
end

function TestSerialize:testPlaceholderReemitsNameWithOriginalTypeControlsAndMode()
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.ghost", controls = { foo = "bar", n = 3 }, mode = "loud", name = "Enrage callout" },
        },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, buildRegistry(), { onUnknown = "placeholder" })
    luaunit.assertEquals(graph.nodes[1].typeKey, "__unknown__")
    luaunit.assertEquals(Serialize.Serialize(graph), data)
end

function TestSerialize:testPlaceholderWithoutNameOmitsIt()
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.ghost", controls = { foo = "bar", n = 3 }, mode = "loud" },
        },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, buildRegistry(), { onUnknown = "placeholder" })
    luaunit.assertEquals(graph.nodes[1].typeKey, "__unknown__")
    luaunit.assertEquals(Serialize.Serialize(graph), data)
end

function TestSerialize:testDeserializeLoadsGraphWithNoNameField()
    local data = {
        version = 1,
        nodes = {
            { id = 1, type = "fixture.trigger", controls = {} },
            { id = 3, type = "fixture.action", controls = { value = 7 } },
        },
        connections = {
            { fromNode = 1, fromPin = "out", toNode = 3, toPin = "in" },
        },
    }

    local graph = Serialize.Deserialize(data, buildRegistry())
    luaunit.assertIsNil(graph.nodes[1].name)
    luaunit.assertIsNil(graph.nodes[3].name)
    luaunit.assertEquals(Serialize.Serialize(graph), data)
end

--- Registered migrate functions (issue #7) ----------------------------------------

-- The plugin owns its cursor. LibNodeGraph does not read the integer.
-- A missing migrations table or a missing key is level 0. Steps whose number
-- is greater than the saved level and at most current run. A number with no
-- step is a gap. The function then stores current. A saved level above
-- current refuses and does not write.
local function registerCursor(registry, key, current, steps)
    registry:RegisterMigrate(function(graph, layout, context)
        local saved = 0
        if type(graph.migrations) == "table" and graph.migrations[key] ~= nil then
            saved = graph.migrations[key]
        end
        if saved > current then
            return false
        end
        if saved < current then
            if type(graph.migrations) ~= "table" then
                graph.migrations = {}
            end
            for n = saved + 1, current do
                local step = steps and steps[n]
                if step ~= nil then
                    step(graph, layout, context)
                end
            end
            graph.migrations[key] = current
        end
        return true
    end)
end

function TestSerialize:testMissingMigrationsTableIsLevelZero()
    registerCursor(self.registry, "ExamplePlugin", 2, nil)
    local data = {
        version = 1,
        nodes = {},
        connections = {},
    }

    local accepted = self.registry:Migrate(data, nil, nil)

    luaunit.assertEquals(accepted, true)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 2)
    luaunit.assertEquals(data.version, 1)
end

function TestSerialize:testSavedLevelEqualToCurrentLeavesTheGraphUnchanged()
    registerCursor(self.registry, "ExamplePlugin", 2, {
        [2] = function(graph)
            graph.nodes[1].controls.a = 99
        end,
    })
    local data = {
        version = 1,
        migrations = { ExamplePlugin = 2 },
        nodes = { { id = 1, type = "fixture.add", controls = { a = 1, b = 2 } } },
        connections = {},
    }

    local accepted = self.registry:Migrate(data, nil, nil)

    luaunit.assertEquals(accepted, true)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 2)
    luaunit.assertEquals(data.nodes[1].controls.a, 1)
    luaunit.assertEquals(data.nodes[1].controls.b, 2)
end

function TestSerialize:testSavedLevelBelowCurrentEndsAtCurrent()
    registerCursor(self.registry, "ExamplePlugin", 3, {
        [2] = function(graph)
            graph.nodes[1].controls.a = 2
        end,
        [3] = function(graph)
            graph.nodes[1].controls.b = 3
        end,
    })
    local data = {
        version = 1,
        migrations = { ExamplePlugin = 1 },
        nodes = { { id = 1, type = "fixture.add", controls = { a = 0, b = 0 } } },
        connections = {},
    }

    local accepted = self.registry:Migrate(data, nil, nil)

    luaunit.assertEquals(accepted, true)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 3)
    luaunit.assertEquals(data.nodes[1].controls.a, 2)
    luaunit.assertEquals(data.nodes[1].controls.b, 3)
end

function TestSerialize:testGapNumberIsSkippedAndLevelBecomesCurrent()
    registerCursor(self.registry, "ExamplePlugin", 3, {
        [1] = function(graph)
            graph.nodes[1].name = "one"
        end,
        [3] = function(graph)
            graph.nodes[1].name = graph.nodes[1].name .. "-three"
        end,
    })
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.add", controls = { a = 0, b = 0 } } },
        connections = {},
    }

    local accepted = self.registry:Migrate(data, nil, nil)

    luaunit.assertEquals(accepted, true)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 3)
    luaunit.assertEquals(data.nodes[1].name, "one-three")
    luaunit.assertEquals(data.nodes[1].controls.a, 0)
end

function TestSerialize:testMissingPluginKeyIsLevelZero()
    registerCursor(self.registry, "ExamplePlugin", 1, {
        [1] = function(graph)
            graph.nodes[1].controls.a = 4
        end,
    })
    local data = {
        version = 1,
        migrations = { OtherPlugin = 9 },
        nodes = { { id = 1, type = "fixture.add", controls = { a = 0, b = 0 } } },
        connections = {},
    }

    local accepted = self.registry:Migrate(data, nil, nil)

    luaunit.assertEquals(accepted, true)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 1)
    luaunit.assertEquals(data.migrations.OtherPlugin, 9)
    luaunit.assertEquals(data.nodes[1].controls.a, 4)
end

function TestSerialize:testLowerLevelWithNoGraphChangeStillWritesCurrent()
    registerCursor(self.registry, "ExamplePlugin", 2, nil)
    local data = {
        version = 1,
        migrations = { ExamplePlugin = 0 },
        nodes = { { id = 1, type = "fixture.trigger", controls = {} } },
        connections = {},
    }

    local accepted = self.registry:Migrate(data, nil, nil)

    luaunit.assertEquals(accepted, true)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 2)
    luaunit.assertEquals(data.nodes[1].type, "fixture.trigger")
    luaunit.assertEquals(data.nodes[1].controls, {})
end

function TestSerialize:testMigrateSeesAControlWhosePinIsGone()
    -- fixture.add's Pins are a and b. AddNode keeps a Control only when its name
    -- is a current data input, so `retired` is already gone once a Node exists.
    self.registry:RegisterMigrate(function(graph)
        local controls = graph.nodes[1].controls
        if controls.retired ~= nil then
            controls.a = controls.retired
        end
        return true
    end)
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.add", controls = { a = 1, retired = 99 } } },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry)

    luaunit.assertEquals(graph:GetControl(1, "a"), 99)
end

function TestSerialize:testSavedLevelAboveCurrentBuildsNoGraph()
    registerCursor(self.registry, "ExamplePlugin", 2, {
        [2] = function(graph)
            graph.nodes[1].controls.a = 99
        end,
    })
    local data = {
        version = 1,
        migrations = { ExamplePlugin = 5 },
        nodes = { { id = 1, type = "fixture.add", controls = { a = 1, b = 2 } } },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry)

    luaunit.assertIsNil(graph)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 5)
    luaunit.assertEquals(data.nodes[1].controls.a, 1)
end

function TestSerialize:testRefusalKeepsAnEarlierFunctionsEdit()
    self.registry:RegisterMigrate(function(graph)
        graph.migrations = { PluginA = 1 }
        graph.nodes[1].controls.a = 8
        return true
    end)
    self.registry:RegisterMigrate(function()
        return false
    end)
    self.registry:RegisterMigrate(function(graph)
        graph.nodes[1].controls.b = 7
        graph.migrations.PluginB = 1
        return true
    end)
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.add", controls = { a = 1, b = 2 } } },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry)

    luaunit.assertIsNil(graph)
    luaunit.assertEquals(data.migrations.PluginA, 1)
    luaunit.assertIsNil(data.migrations.PluginB)
    luaunit.assertEquals(data.nodes[1].controls.a, 8)
    luaunit.assertEquals(data.nodes[1].controls.b, 2)
end

function TestSerialize:testLayoutIsPassedThroughAndReturned()
    local layout = { [1] = { x = 0, y = 0 } }
    self.registry:RegisterMigrate(function(graph, gotLayout)
        gotLayout[1].x = 40
        gotLayout.seen = true
        graph.migrations = { ExamplePlugin = 1 }
        return true
    end)
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.trigger", controls = {} } },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry, { layout = layout })

    luaunit.assertNotIsNil(graph)
    luaunit.assertEquals(layout[1].x, 40)
    luaunit.assertEquals(layout.seen, true)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 1)
end

function TestSerialize:testOmittedLayoutArrivesEmpty()
    self.registry:RegisterMigrate(function(graph, gotLayout)
        if gotLayout == nil then
            graph.migrations = { ExamplePlugin = 1 }
        else
            graph.migrations = { ExamplePlugin = 2 }
        end
        return true
    end)
    local data = {
        version = 1,
        nodes = {},
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry)

    luaunit.assertNotIsNil(graph)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 1)
end

function TestSerialize:testContextIsPassedThroughUnread()
    local context = { preset = "alpha", extra = 3 }
    self.registry:RegisterMigrate(function(graph, _, gotContext)
        graph.nodes[1].name = gotContext.preset
        graph.migrations = { ExamplePlugin = gotContext.extra }
        return true
    end)
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.trigger", controls = {} } },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry, { context = context })

    luaunit.assertEquals(graph.nodes[1].name, "alpha")
    luaunit.assertEquals(data.migrations.ExamplePlugin, 3)
    luaunit.assertEquals(context.preset, "alpha")
    luaunit.assertEquals(context.extra, 3)
end

function TestSerialize:testSerializeCopiesMigrations()
    registerCursor(self.registry, "ExamplePlugin", 2, nil)
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.trigger", controls = {} } },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry)
    local out = Serialize.Serialize(graph)

    luaunit.assertEquals(out.migrations.ExamplePlugin, 2)
    luaunit.assertEquals(out.version, 1)
    out.migrations.Other = 1
    luaunit.assertIsNil(data.migrations.Other)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 2)
end

function TestSerialize:testLenientSerializeKeepsMigrations()
    registerCursor(self.registry, "ExamplePlugin", 2, nil)
    local data = {
        version = 1,
        migrations = { ExamplePlugin = 2 },
        nodes = { { id = 1, type = "fixture.ghost", controls = { foo = "bar" } } },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry, { onUnknown = "placeholder" })
    local out = Serialize.Serialize(graph)

    luaunit.assertEquals(graph.nodes[1].typeKey, "__unknown__")
    luaunit.assertEquals(out.migrations.ExamplePlugin, 2)
    luaunit.assertEquals(out.nodes[1].type, "fixture.ghost")
    luaunit.assertEquals(out.nodes[1].controls.foo, "bar")
    luaunit.assertEquals(out.version, 1)
end

function TestSerialize:testVersionIntegerIsUnchangedByTheWalkAndRoundTrips()
    registerCursor(self.registry, "ExamplePlugin", 1, nil)
    local data = {
        version = 4,
        nodes = { { id = 1, type = "fixture.trigger", controls = {} } },
        connections = {},
    }

    local accepted = self.registry:Migrate(data, nil, nil)
    luaunit.assertEquals(accepted, true)
    luaunit.assertEquals(data.version, 4)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 1)

    local graph = Serialize.Deserialize(data, self.registry)
    luaunit.assertNotIsNil(graph)
    luaunit.assertEquals(data.version, 4)

    local out = Serialize.Serialize(graph)
    luaunit.assertEquals(out.version, 1)
    luaunit.assertEquals(out.migrations.ExamplePlugin, 1)

    local again = Serialize.Deserialize(out, buildRegistry())
    luaunit.assertEquals(Serialize.Serialize(again).version, 1)
end

function TestSerialize:testTwoPluginsKeepSeparateKeysInRegistrationOrder()
    self.registry:RegisterMigrate(function(graph)
        local saved = 0
        if type(graph.migrations) == "table" and graph.migrations.PluginA ~= nil then
            saved = graph.migrations.PluginA
        end
        if saved > 1 then
            return false
        end
        if saved < 1 then
            if type(graph.migrations) ~= "table" then
                graph.migrations = {}
            end
            graph.nodes[1].controls.a = 1
            graph.migrations.PluginA = 1
        end
        return true
    end)
    self.registry:RegisterMigrate(function(graph)
        local saved = 0
        if type(graph.migrations) == "table" and graph.migrations.PluginB ~= nil then
            saved = graph.migrations.PluginB
        end
        if saved > 1 then
            return false
        end
        if saved < 1 then
            if type(graph.migrations) ~= "table" then
                graph.migrations = {}
            end
            graph.nodes[1].controls.b = graph.nodes[1].controls.a
            graph.migrations.PluginB = 1
        end
        return true
    end)
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.add", controls = { a = 0, b = 0 } } },
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry)
    local out = Serialize.Serialize(graph)

    luaunit.assertEquals(graph:GetControl(1, "a"), 1)
    luaunit.assertEquals(graph:GetControl(1, "b"), 1)
    luaunit.assertEquals(out.migrations.PluginA, 1)
    luaunit.assertEquals(out.migrations.PluginB, 1)
end

function TestSerialize:testMigrateAssertsWhenTheFunctionReturnsNeitherTrueNorFalse()
    self.registry:RegisterMigrate(function()
        -- A missing return is not a refusal. The annotation says boolean, and this
        -- return is the bad value the walk has to reject.
        ---@diagnostic disable-next-line: return-type-mismatch
        return nil
    end)
    local data = {
        version = 1,
        nodes = {},
        connections = {},
    }
    luaunit.assertErrorMsgContains("true or false", function()
        self.registry:Migrate(data, nil, nil)
    end)
end

function TestSerialize:testSerializeOmitsMigrationsWhenAbsent()
    self.graph:AddNode("fixture.trigger")
    local data = Serialize.Serialize(self.graph)
    luaunit.assertIsNil(data.migrations)
    luaunit.assertEquals(data.version, 1)
    luaunit.assertEquals(#data.nodes, 1)
    luaunit.assertEquals(#data.connections, 0)
end

function TestSerialize:testMigrateWalkDoesNotBuildALiveGraph()
    registerCursor(self.registry, "ExamplePlugin", 1, {
        [1] = function(graph)
            graph.nodes[1].controls.a = 5
        end,
    })
    local data = {
        version = 1,
        nodes = { { id = 1, type = "fixture.add", controls = { a = 1, b = 2 } } },
        connections = {},
    }

    local accepted = self.registry:Migrate(data, nil, nil)

    luaunit.assertEquals(accepted, true)
    luaunit.assertEquals(data.nodes[1].type, "fixture.add")
    luaunit.assertIsNil(data.nodes[1].typeKey)
    luaunit.assertEquals(data.nodes[1].controls.a, 5)
    luaunit.assertEquals(data.nodes[1].controls.b, 2)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 1)
end

function TestSerialize:testMigrateErrorPropagates()
    self.registry:RegisterMigrate(function()
        error("migrate blew up")
    end)
    local data = {
        version = 1,
        nodes = {},
        connections = {},
    }
    luaunit.assertErrorMsgContains("migrate blew up", function()
        Serialize.Deserialize(data, self.registry)
    end)
end

function TestSerialize:testOmittedContextArrivesEmpty()
    self.registry:RegisterMigrate(function(graph, _, gotContext)
        if gotContext == nil then
            graph.migrations = { ExamplePlugin = 1 }
        else
            graph.migrations = { ExamplePlugin = 2 }
        end
        return true
    end)
    local data = {
        version = 1,
        nodes = {},
        connections = {},
    }

    local graph = Serialize.Deserialize(data, self.registry)

    luaunit.assertNotIsNil(graph)
    luaunit.assertEquals(data.migrations.ExamplePlugin, 1)
end

function TestSerialize:testImportJsonForwardsLayout()
    local layout = { [1] = { x = 0, y = 0 } }
    self.registry:RegisterMigrate(function(graph, gotLayout)
        gotLayout[1].x = 12
        graph.migrations = { ExamplePlugin = 1 }
        return true
    end)
    local text = '{"version":1,"nodes":[{"id":1,"type":"fixture.trigger","controls":{}}],"connections":[]}'

    local graph = Serialize.ImportJSON(text, self.registry, nil, { layout = layout })
    local out = Serialize.Serialize(graph)

    luaunit.assertEquals(layout[1].x, 12)
    luaunit.assertEquals(out.migrations.ExamplePlugin, 1)
    luaunit.assertEquals(out.nodes[1].type, "fixture.trigger")
end

return TestSerialize
