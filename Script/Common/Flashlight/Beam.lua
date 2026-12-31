local Beam = {}
local Aim = UGCGameSystem.UGCRequire('Script.Common.Flashlight.Aim')

-- 单位锥台的两端与原光束一致，截断时始终沿同一条母线取点。
local nearRadius, farRadius = .009, .21
local referenceSlope = math.tan(math.rad(22))

-- 文件内使用。远端顶点和贴图坐标截到同一位置，保留肩膀到截面之间的形状与亮度分布。
function Beam.Clip(shape, t)
    local radius = nearRadius + (farRadius - nearRadius) * t
    for i = 2, #shape.vertices, 2 do
        local v, n = shape.vertices[i], shape.normals[i]
        v.X, v.Y, v.Z = t, radius * n.Y, radius * n.Z
        shape.uv[i].X = t
    end
    shape.fraction = t
end

-- 文件内使用。每束光只建立一次拓扑，后续仅在截面变化时更新原网格。
function Beam.Build(mesh, material, t)
    local vs, uv, ns, ix = {}, {}, {}, {}
    for j = 0, 24 do
        local angle = j * math.pi / 12
        local y, z = math.cos(angle), math.sin(angle)
        for k = 0, 1 do
            vs[#vs+1] = {X=0, Y=nearRadius*y, Z=nearRadius*z}
            ns[#ns+1] = {X=nearRadius-farRadius, Y=y, Z=z}
            uv[#uv+1] = {X=0, Y=j/24}
        end
        if j > 0 then
            local i = (j-1)*2
            for _, idx in ipairs({i,i+1,i+3,i,i+3,i+2,i+3,i+1,i,i+2,i+3,i}) do ix[#ix+1] = idx end
        end
    end
    local shape = {vertices=vs, normals=ns, uv=uv}
    Beam.Clip(shape, t)
    mesh:CreateMeshSection_LinearColor(0, vs, ix, ns, uv, {}, {}, false)
    mesh:SetMaterial(0, material)
    return shape
end

function Beam.Update(s, eye, aim, f, target, cone, range)
    local c = s.control
    local start = Aim.BeamStart(c, s.pawn, eye, aim.Yaw)
    Beam.Place(s, start, f, target, cone or c.cone, range or c.range)
end

-- 本人和队友共享裁切逻辑。缩放始终取完整射程，命中距离只决定截面位置。
function Beam.Place(s, start, f, target, cone, range)
    local mesh = s.rig.LabBeam
    local d = Vector.New(target.X-start.X, target.Y-start.Y, target.Z-start.Z)
    local bAhead = range > 0 and d.X*f.X+d.Y*f.Y+d.Z*f.Z > 12
    if bAhead then
        local length = math.sqrt(d.X*d.X+d.Y*d.Y+d.Z*d.Z)
        local t = math.min(length / range, 1)
        local shape = s.beamShape
        if not shape then
            s.beamShape = Beam.Build(mesh, s.haze, t)
        elseif math.abs(shape.fraction - t) * range > .1 or (t == 1 and shape.fraction < 1) then
            -- 忽略挂点呼吸和坐标舍入造成的毫米级抖动，恢复完整射程时精确对齐。
            Beam.Clip(shape, t)
            mesh:UpdateMeshSection_LinearColor(0, shape.vertices, shape.normals, shape.uv, {}, {})
        end
        mesh:K2_SetWorldLocationAndRotation(start, UGCMathUtility.MakeRotFromX(d), false, nil, true)
        local scale = range * cone / referenceSlope
        mesh:SetWorldScale3D(Vector.New(range, scale, scale))
    end
    if mesh.bVisible ~= bAhead then mesh:SetVisibility(bAhead, false) end
end

return Beam
