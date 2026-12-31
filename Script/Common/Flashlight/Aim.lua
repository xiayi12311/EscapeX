-- 表面投影使用相机原点。光束可从挂点或角色偏移出发，瞄准同一光斑。
local Aim={}

function Aim.Resolve(c,rot)
    local pitch=(rot.Pitch+180)%360-180
    local limited=pitch
    if c.bLimit then limited=math.max(-c.down,math.min(c.up,pitch)) end
    local aim={Pitch=limited,Yaw=rot.Yaw,Roll=0}
    local a,b=math.rad(rot.Yaw),math.rad(limited)
    return aim,Vector.New(math.cos(a)*math.cos(b),math.sin(a)*math.cos(b),math.sin(b)),math.abs(limited-pitch)>.001
end

function Aim.Target(eye,f,d)
    return Vector.New(eye.X+f.X*d,eye.Y+f.Y*d,eye.Z+f.Z*d)
end

function Aim.BeamStart(c,pawn,eye,yaw)
    if c.beamOrigin==0 then return eye end
    if c.beamOrigin==2 and c.socket and c.socket~="" and c.socket~="None" then
        local mesh=pawn.Mesh
        if mesh and UE.IsValid(mesh) and mesh:DoesSocketExist(c.socket) then
            local pos=mesh:GetSocketLocation(c.socket)
            if pos then
                -- 仅调整挂点的世界高度。相机与无挂点回退各自保留原来的起点。
                local offset = c.socketOffsetZ or 0
                if offset == 0 then return pos end
                return Vector.New(pos.X, pos.Y, pos.Z+offset)
            end
        end
    end
    local t=math.rad(yaw)
    local x,y=math.cos(t),math.sin(t)
    local root=pawn:K2_GetActorLocation()
    return Vector.New(root.X+c.forward*x-c.right*y,root.Y+c.forward*y+c.right*x,root.Z+c.height)
end

return Aim
