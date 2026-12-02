local diag = require("diag_intro_pickup")

return {
    cine_chain_detected = function()
        assert(diag.is_cine_chain({ "CineCameraActor_C", "CineCameraActor", "CameraActor", "Actor" }))
        assert(not diag.is_cine_chain({ "BP_PlayerCharacter_C", "DrdPlayerCharacter", "Character" }))
        assert(not diag.is_cine_chain(nil))
    end,
    near_summary_filters_and_sorts = function()
        local o = { X = 0, Y = 0, Z = 0 }
        local rows = {
            { name = "Far", loc = { X = 1000, Y = 0, Z = 0 } },
            { name = "B", loc = { X = 300, Y = 0, Z = 0 } },
            { name = "A", loc = { X = 0, Y = 120, Z = 0 } },
        }
        assert(diag.near_summary(rows, o, 600) == "A@120cm | B@300cm")
        assert(diag.near_summary({}, o, 600) == "")
    end,
}
