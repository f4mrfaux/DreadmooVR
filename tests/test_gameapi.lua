local gameapi = require("gameapi")

-- Fake UEVR objects: a class with a name and a super accessor.
local function fake_class(names, accessor)
    local nodes = {}
    for i = #names, 1, -1 do
        local nxt = nodes[i + 1]
        local node = { name = names[i] }
        node.get_fname = function(self) return { to_string = function() return self.name end } end
        node[accessor] = function() return nxt end
        nodes[i] = node
    end
    return { get_class = function() return nodes[1] end }
end

local CHAIN = { "BP_FishingController_C", "DrdFishingControllerBase", "Pawn", "Actor", "Object" }

return {
    test_class_chain_walks_supers = function()
        local got = gameapi.class_chain(fake_class(CHAIN, "get_super"))
        assert(table.concat(got, ",") == table.concat(CHAIN, ","), table.concat(got, ","))
    end,

    test_class_chain_super_struct_spelling = function()
        local got = gameapi.class_chain(fake_class(CHAIN, "get_super_struct"))
        assert(#got == 5 and got[2] == "DrdFishingControllerBase")
    end,

    test_class_chain_nil_object = function()
        assert(#gameapi.class_chain(nil) == 0)
    end,
    test_interactables_in_range_reads_property_and_skips_bad = function()
        local good = { K2_GetComponentLocation = function() return { x = 1, y = 2, z = 3 } end }
        local bad = { K2_GetComponentLocation = function() error("stale component") end }
        local comp = { InteractablesInRange = { good, bad }, SearchRange = 250 }
        local cls = {}
        local saved = _G.uevr
        _G.uevr = { api = { find_uobject = function(_, n)
            if n == "Class /Script/Dreadmoor.DrdPlayerInteractionComponent" then return cls end end } }
        local pawn = { GetComponentByClass = function(_, c) if c == cls then return comp end end }
        local got = gameapi.interactables_in_range(pawn)
        local range = gameapi.search_range(pawn)
        local wrote = gameapi.set_current_interactable(pawn, good)
        _G.uevr = saved
        assert(#got == 1 and got[1].comp == good, "only the readable entry is kept")
        assert(got[1].loc.X == 1 and got[1].loc.Y == 2 and got[1].loc.Z == 3, "location normalised to X/Y/Z")
        assert(range == 250, "SearchRange read")
        assert(wrote == true and comp.CurrentInteractableTarget == good, "target written")
        assert(#gameapi.interactables_in_range(nil) == 0, "no pawn gives an empty list")
    end,
    hook_component_found_by_runtime_name = function()
        -- At runtime the SCS template "Hook_GEN_VARIABLE" is instanced as "Hook"; the gun has
        -- no reflected .Hook field and HookUpdate_1 must not match.
        local function comp(full) return { get_full_name = function() return full end, AttachChildren = {} } end
        local decoy = comp("StaticMeshComponent /Game/Map.Map:PersistentLevel.BP_HookGunEquipment_C_1.HookUpdate_1")
        local hook = comp("StaticMeshComponent /Game/Map.Map:PersistentLevel.BP_HookGunEquipment_C_1.Hook")
        local root = comp("SceneComponent /Game/Map.Map:PersistentLevel.BP_HookGunEquipment_C_1.Root")
        root.AttachChildren = { decoy, hook }
        local gun = { RootComponent = root }
        assert(gameapi.hook_component(gun) == hook, "runtime-named Hook found, decoy skipped")
        local direct = {}
        assert(gameapi.hook_component({ Hook = direct }) == direct, "reflected field wins")
        local old = comp("X /Game/M.M:L.BP_HookGunEquipment_C_1.Hook_GEN_VARIABLE")
        assert(gameapi.hook_component({ RootComponent = { AttachChildren = { old } } }) == old, "template name still accepted")
        assert(gameapi.hook_component(nil) == nil)
    end,
    test_puzzle_panel_view_by_view_target_class = function()
        local panel = fake_class({ "BP_WaterPuzzle_RemoteController_FirstPuzzle_C", "BP_WaterPuzzle_RemoteController_C", "Actor" }, "get_super")
        local pawn = fake_class({ "BP_PlayerCharacter_C", "DrdPlayerCharacter", "Pawn" }, "get_super")
        local function pc(vt) return { GetViewTarget = function() return vt end } end
        assert(gameapi.puzzle_panel_view(pc(panel)) == panel)
        assert(gameapi.puzzle_panel_view(pc(pawn)) == nil)
        assert(gameapi.puzzle_panel_view(pc(nil)) == nil)
        assert(gameapi.puzzle_panel_view(nil) == nil)
        assert(gameapi.puzzle_panel_view({ GetViewTarget = function() error("gone") end }) == nil)
    end,
}
