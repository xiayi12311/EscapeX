---@class ZombieBossProj_C:PESkillProjectileBase
---@field ParticleSystem UParticleSystemComponent
---@field Sphere USphereComponent
--Edit Below--
-- 本文件遵循 EscapeX 项目的授权约定。
-- 二阶段变异班主任「腐蚀毒雨」投射物脚本：在服务端命中/停止落点时通知 DefenseService
-- 在操场导航网格上生成召唤小怪（单枚投射物严格只触发一次）。
local ZombieBossProj = {}

-- 校验引擎对象是否仍有效。
local function valid(object)
    return object ~= nil and KismetSystemLibrary.IsValid(object)
end

-- 从命中结果或投射物当前位置提取有效落点坐标，避免零向量落点把小怪刷到世界原点。
local function resolveImpactLocation(self, hitResult)
    if hitResult then
        local pt = hitResult.ImpactPoint or hitResult.Location
        if pt and (math.abs(pt.X or 0) > 1 or math.abs(pt.Y or 0) > 1 or math.abs(pt.Z or 0) > 1) then
            return {X = pt.X, Y = pt.Y, Z = pt.Z}
        end
    end
    local pos = self:K2_GetActorLocation()
    if pos then
        return {X = pos.X, Y = pos.Y, Z = pos.Z}
    end
    return nil
end

-- 在服务端落点请求生成一个毒雨召唤小怪，并打上防重入标记确保每枚毒液只召唤一次。
local function triggerPoisonSummon(self, hitResult)
    if not self:HasAuthority() or self.BossSummonHandled then return end
    self.BossSummonHandled = true
    local loc = resolveImpactLocation(self, hitResult)
    if not loc then
        ugcprint('[ZombieBossProj] ERROR: unable to resolve impact location for summon')
        return
    end
    local gm = UGCGameSystem.GetGameMode()
    if not valid(gm) then return end
    local DefenseService = UGCGameSystem.UGCRequire('Script.Gameplay.ZombieDefense.DefenseService')
    DefenseService.TrySpawnBossSummon(gm, loc)
end

-- 投射物碰撞处理完原生伤害 Action 后触发落点召唤。
function ZombieBossProj:PostReceiveOnImpactBP(ImpactResult, TargetData)
    triggerPoisonSummon(self, ImpactResult)
end

-- 投射物完全停止时作为兜底入口（例如直接触地停止而未走 Impact 回调的情况）。
function ZombieBossProj:ReceiveStoppedBP(LastHitResult)
    triggerPoisonSummon(self, LastHitResult)
end

return ZombieBossProj
