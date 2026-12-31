-- D+ 共用三个材质实例。按三角形重心分档，保留原三角形和光斑 UV。
local Bands={}

function Bands.Config(component)
    local start=math.max(0,component.LampFadeStartCm or 200)
    local finish=math.max(start+1,component.LampFadeEndCm or 1200)
    local bright=math.max(0,component.LampNearGain or 1)
    local dim=math.min(bright,math.max(0,component.LampFarGain or .45))
    local power=math.max(.01,component.LampFalloffPower or 2)
    -- 默认指数 2 时，u 为归一化平方距离，亮度为 bright/(1+(bright/dim-1)*u)。
    -- 反求亮度降幅达到 25%、75% 的距离平方。远端指定为 0 时用 (1-u)/(1+u) 平滑降到零。
    local ratio=dim>0 and dim/bright or .5
    local base=start*start
    local span=finish*finish-base
    local function threshold(drop)
        local u=drop*ratio/(1-drop+drop*ratio)
        return base+span*u^(2/power)
    end
    return {firstSq=threshold(.25),secondSq=threshold(.75),
        gains={bright,(bright+dim)*.5,dim},bUniform=bright==dim}
end

-- 木板等单个接收物使用与表面相同的阈值。入参为平方厘米。
function Bands.IndexSquared(config,distanceSq)
    if config.bUniform or distanceSq<config.firstSq then return 1 end
    if distanceSq<config.secondSq then return 2 end
    return 3
end

-- 文件内使用。每个已发布的 field 对应一份只读世界坐标网格。
-- 灯仅旋转时沿用上次的分组和索引。平移或生成新网格后重新判断。
function Bands.Layout(config,field,view)
    local points,ids=field.points,field.indices
    local count=#ids
    local groups={}
    local ox,oy,oz=3*view.X,3*view.Y,3*view.Z
    local first,second=9*config.firstSq,9*config.secondSq
    local layout={config=config,X=view.X,Y=view.Y,Z=view.Z}
    local single
    for i=1,count,3 do
        local a,b,c=points[ids[i]],points[ids[i+1]],points[ids[i+2]]
        -- 比较三倍重心偏移的平方，省去逐三角形除法和开方。
        local x,y,z=a.X+b.X+c.X-ox,a.Y+b.Y+c.Y-oy,a.Z+b.Z+c.Z-oz
        local d=x*x+y*y+z*z
        local band=3
        if d<first then band=1 elseif d<second then band=2 end
        groups[#groups+1]=band
        if i==1 then single=band elseif single~=band then single=nil end
    end
    layout.single=single
    if not single then
        local maps={{},{},{}}
        for i=1,3 do layout[i]={src={},ix={}} end
        for g=1,#groups do
            local i=3*g-2
            local n=groups[g]
            local map,part=maps[n],layout[n]
            local src,ix=part.src,part.ix
            local j=#ix
            for k=i,i+2 do
                local id=ids[k]
                local localId=map[id]
                if not localId then
                    localId=#src
                    src[localId+1]=id
                    map[id]=localId
                end
                j=j+1
                ix[j]=localId
            end
            ix[j+1],ix[j+2],ix[j+3]=ix[j-2],ix[j],ix[j-1]
        end
    end
    field.bandLayout=layout
    return layout
end

function Bands.Partition(config,field,view,vs,uv,ns)
    if config.bUniform then return nil,1 end
    local layout=field.bandLayout
    if not layout or layout.config~=config or layout.X~=view.X or layout.Y~=view.Y or layout.Z~=view.Z then
        layout=Bands.Layout(config,field,view)
    end
    if layout.single then return nil,layout.single end
    local sections={}
    for i=1,3 do
        local src=layout[i].src
        local positions,coords,normals={},{},{}
        for j=1,#src do
            local id=src[j]
            positions[j],coords[j],normals[j]=vs[id],uv[id],ns[id]
        end
        sections[i]={vs=positions,uv=coords,ns=normals,ix=layout[i].ix}
    end
    return sections
end

return Bands
