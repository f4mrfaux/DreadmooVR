local fix = require("intro_stereo_fix")

local CINE = { "CineCameraActor_C", "CineCameraActor", "CameraActor", "Actor" }
local PAWN = { "BP_PlayerCharacter_C", "DrdPlayerCharacter", "Character", "Pawn", "Actor" }

local function cine_actor(weight)
    local cam = { PostProcessBlendWeight = weight }
    return { GetCineCameraComponent = function() return cam end }, cam
end

return {
    intro_fix_detects_cine_camera_chain = function()
        assert(fix.is_cine_chain(CINE))
        assert(not fix.is_cine_chain(PAWN))
        assert(not fix.is_cine_chain(nil))
    end,
    intro_fix_zeroes_cine_post_process_weight = function()
        local vt, cam = cine_actor(1.0)
        assert(fix.apply(vt, CINE) == true, "reports that it wrote the weight")
        assert(cam.PostProcessBlendWeight == 0.0)
        assert(fix.apply(vt, CINE) == false, "already zero: no second write")
    end,
    intro_fix_leaves_non_cine_view_targets_alone = function()
        local vt, cam = cine_actor(1.0)
        assert(fix.apply(vt, PAWN) == false)
        assert(cam.PostProcessBlendWeight == 1.0)
        assert(fix.apply(nil, CINE) == false)
    end,
    intro_fix_survives_missing_camera_component = function()
        local vt = { GetCineCameraComponent = function() error("no component") end }
        assert(fix.apply(vt, CINE) == false)
    end,
}
