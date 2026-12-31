-- 仅在本地调试启用。一次更新只归入一个窗口，逐段相减，分帧等待不计入。
local Perf={}
local G=UGCGameSystem

function Perf.Timer(pawn)
    local timer=GameplayStatics or UE.UGameplayStatics or UE.GameplayStatics
    if not timer then timer=UGCObjectUtility.GetClassDefaultObject(UGCObjectUtility.FindClass("GameplayStatics")) end
    return function()
        local sec,fraction=timer.GetAccurateRealTime(pawn,0,0)
        return (sec+fraction)*1000
    end
end

function Perf.Enable(s,bEnabled)
    if G.IsServer() then return false end
    if not bEnabled then
        Perf.Flush(s)
        s.perf=nil
        return true
    end
    if not G.IsDebug() or G.GetPlatformInfo()~="PIE" then return false end
    if s.perf then return true end
    local clock=s.clock or Perf.Timer(s.pawn)
    s.perf={clock=clock,run=string.format("%.0f",clock()*1000),seq=0,n=0,updates=0,uploads=0}
    return true
end

function Perf.Flush(s)
    local p=s.perf
    if not p or p.n==0 then return end
    p.seq=p.seq+1
    local tag=string.format(" module=EscapeLight side=client run=%s seq=%d n=%d",p.run,p.seq,p.n)
    ugcprint("[OLA] type=perf"..tag.." metric=patch values_ms="..table.concat(p.values,","))
    ugcprint("[OLA] type=event"..tag..string.format(
        " event=patch_stats scans=%d base_cast=%d extra=%d max_extra=%d uploads=%d triangles=%d scan_ms=%.3f build_ms=%.3f submit_ms=%.3f",
        p.seeds+p.refines,p.baseCast,p.extra,p.maxExtra,p.uploaded,p.triangles,p.scan,p.build,p.submit))
    ugcprint("[OLA] type=event"..tag..string.format(
        " event=patch_split seeds=%d refines=%d refine_cast=%d retries=%d saved=%d all_known=%d select_ms=%.3f clip_ms=%.3f seed_ray_ms=%.3f refine_ray_ms=%.3f other_ms=%.3f",
        p.seeds,p.refines,p.refineCast,p.retries,p.saved,p.allKnown,p.select,p.clip,p.seedRay,p.refineRay,p.other))
    ugcprint("[OLA] type=event"..tag..string.format(
        " event=patch_history range_cm=%.0f half_deg=%.2f moving=%d still=%d kept=%d detail=%d checks=%d extended=%d reuse_ms=%.3f check_ms=%.3f",
        s.sampleRange or 0,math.deg(math.atan(s.sampleCone or 0)),s.gridSize or 0,s.bAdaptive and math.max(s.gridSize or 0,s.stillGridSize or 0) or (s.gridSize or 0),
        p.kept,p.detail,p.checks,p.extended,p.reuse,p.check))
    ugcprint("[OLA] type=event"..tag..string.format(
        " event=patch_select bvh_ms=%.3f first_ms=%.3f group_ms=%.3f new_groups=%d groups=%d candidates=%d emitted=%d",
        p.bvhMs,p.firstMs,math.max(0,p.select-p.bvhMs-p.firstMs),p.newGroups,p.groups,p.candidates,p.emitted))
    ugcprint("[OLA] type=event"..tag..string.format(
        " event=patch_hits slack=%d traces=%d skipped=%d known=%d slack_hits=%d edge_hits=%d fallback=%d trace_ms=%.3f filter_ms=%.3f match_ms=%.3f",
        s.bSampleSlack and 1 or 0,p.traces,p.skipped,p.covered,p.slackHits,p.edgeHits,p.fallback,p.traceMs,p.filterMs,p.matchMs))
    ugcprint("[OLA] type=event"..tag..string.format(
        " event=patch_warm steps=%d warm_only=%d faces=%d warm_ms=%.3f max_warm_ms=%.3f",
        p.warmSteps,p.warmOnly,p.warmFaces,p.warmMs,p.warmMax))
    ugcprint("[OLA] type=event"..tag..string.format(
        " event=patch_mesh rebuilt=%d reproject=%d baked_tri=%d other_panel_tri=%d ray_tri=%d edge_delta=%d assemble_ms=%.3f edge_ms=%.3f vertex_ms=%.3f index_ms=%.3f",
        p.rebuilt,p.reproject,p.bakedTri,p.otherTri,p.rayTri,p.edgeDelta,p.assembleMs,p.edgeMs,p.vertexMs,p.indexMs))
    p.n=0
end

function Perf.Begin(p)
    if p.n==0 then
        p.values={}
        p.bvhMs,p.firstMs,p.newGroups,p.groups,p.candidates,p.emitted=0,0,0,0,0,0
        p.traceMs,p.filterMs,p.matchMs,p.traces,p.skipped,p.covered,p.slackHits,p.fallback=0,0,0,0,0,0,0,0
        p.warmSteps,p.warmOnly,p.warmFaces,p.warmMs,p.warmMax,p.edgeHits=0,0,0,0,0,0
        p.rebuilt,p.reproject,p.bakedTri,p.otherTri,p.rayTri,p.edgeDelta=0,0,0,0,0,0
        p.assembleMs,p.edgeMs,p.vertexMs,p.indexMs=0,0,0,0
        p.baseCast=0
        p.kept,p.detail,p.checks,p.extended,p.reuse,p.check=0,0,0,0,0,0
        p.seeds,p.refines,p.extra,p.maxExtra,p.uploaded,p.triangles=0,0,0,0,0,0
        p.saved,p.allKnown,p.refineCast,p.retries=0,0,0,0
        p.scan,p.build,p.submit,p.select,p.clip,p.seedRay,p.refineRay,p.other=0,0,0,0,0,0,0,0
    end
    p.selectDt,p.clipDt,p.rayDt,p.scanDt=0,0,0,0
    p.reuseDt,p.limitDt,p.warmDt=0,0,0
    p.bSampling=true
    p.start=p.clock()
    if p.n==0 then p.first=p.start end
end

function Perf.Finish(s,built,bUploaded)
    local p=s.perf
    local done=p.clock()
    p.bSampling=false
    p.updates=p.updates+1
    local h=s.scanStats
    if h then
        if h.bSeed then
            p.kept=p.kept+h.kept
            p.detail=p.detail+h.detail
            p.checks=p.checks+h.checks
            p.extended=p.extended+h.extensions
            p.reuse=p.reuse+p.reuseDt
            p.check=p.check+p.limitDt
            p.seeds=p.seeds+1
            p.baseCast=p.baseCast+h.cast
            p.seedRay=p.seedRay+p.rayDt
            p.saved=p.saved+h.saved
            if h.bAllKnown then p.allKnown=p.allKnown+1 end
        else
            p.refines=p.refines+1
            p.refineRay=p.refineRay+p.rayDt
            p.refineCast=p.refineCast+h.extra
        end
        p.retries=p.retries+s.regionExtra
        local extra=h.extra+s.regionExtra+(h.checks or 0)
        p.extra=p.extra+extra
        p.maxExtra=math.max(p.maxExtra,extra)
    end
    p.n=p.n+1
    p.values[p.n]=string.format("%.3f",done-p.start)
    if bUploaded then
        p.triangles=p.triangles+s.patchTriangles
        p.uploads,p.uploaded=p.uploads+1,p.uploaded+1
    end
    p.warmMs=p.warmMs+p.warmDt
    p.scan=p.scan+p.scanDt
    p.select=p.select+p.selectDt
    p.clip=p.clip+p.clipDt
    p.other=p.other+math.max(0,p.scanDt-p.warmDt-p.selectDt-p.clipDt-p.rayDt-p.reuseDt-p.limitDt)
    p.build=p.build+(built or done)-p.start-p.scanDt
    if bUploaded then p.submit=p.submit+(done-built) end
    if p.n>=32 or done-p.first>=2000 then Perf.Flush(s) end
end

return Perf
