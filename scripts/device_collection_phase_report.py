"""Read-only fixed-field normalization for saved multi-stage CacheKeeper reports."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import re
import sys

MAX_BYTES=128*1024*1024
BUNDLE=re.compile(r'[A-Za-z0-9][A-Za-z0-9_.-]{0,254}')
SHA=re.compile(r'[0-9a-f]{64}')
TARGETS=(('抖音','com.ss.iphone.ugc.Aweme'),('QQ','com.tencent.mqq'),('百度网盘','com.baidu.netdisk'),('京东','com.360buy.jdmobile'),('Swiftgram','app.swiftgram.ios'))
STAGES={'baseline','normal','prevent','clean','disabled','after'}
REASONS={'none','appDisabled','unsupportedSDK','scopeUnproven','timeLimit','entryLimit','depthLimit','inodeLimit','readError','identityChanged','invalidMetadata','partial','cancelled','interrupted','timeout','notObserved','unknown'}


def _valid_package_version(version):
    return type(version) is str and len(version)<=48 and re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9]+\.[0-9]+)?',version) is not None


def _phone_timestamp(value):
    return type(value) in (int,float) and 0<value<=9007199254740991


def _need(ok,code):
    if not ok: raise ValueError(code)


def _read_json(path):
    path=Path(path); before=path.stat(); _need(before.st_size<=MAX_BYTES,'phaseSourceSize')
    raw=path.read_bytes(); _need(len(raw)<=MAX_BYTES,'phaseSourceSize')
    def unique(pairs):
        out={}
        for key,value in pairs:
            _need(key not in out,'phaseDuplicateJSONKey'); out[key]=value
        return out
    def invalid(value): raise ValueError('phaseJSONConstant')
    data=json.loads(raw.decode('utf-8'),object_pairs_hook=unique,parse_constant=invalid)
    after=path.stat(); _need((before.st_size,before.st_mtime_ns,before.st_ino)==(after.st_size,after.st_mtime_ns,after.st_ino),'phaseSourceChanged')
    digest=hashlib.sha256(raw).hexdigest()
    with path.open('rb') as handle: _need(hashlib.file_digest(handle,'sha256').hexdigest()==digest,'phaseSourceChanged')
    _need(type(data) is dict,'phaseReportShape')
    return data,digest


def _read(path):
    data,digest=_read_json(path)
    _need(type(data.get('apps')) is list,'phaseReportShape')
    _need(type(data.get('generatedAt')) in (int,float) and math.isfinite(data['generatedAt']),'phaseGeneratedAt')
    collection=data.get('collection'); _need(type(collection) is dict and type(collection.get('rescanned')) is bool,'phaseCollectionState')
    apps={}
    for row in data['apps']:
        _need(type(row) is dict and type(row.get('bundle')) is str and BUNDLE.fullmatch(row['bundle']) is not None,'phaseAppShape')
        _need(row['bundle'] not in apps,'phaseDuplicateBundleInSource'); apps[row['bundle']]=row
    return data,apps,digest


def _wrapped(app,key):
    row=app.get(key,{'state':'notObserved'}) if app else {'state':'notObserved'}
    if type(row) is not dict or type(row.get('state')) is not str: return 'invalid',None
    if row['state']!='available': return row['state'],None
    return ('available',row['data']) if type(row.get('data')) is dict else ('invalid',None)


def _events(app):
    state,data=_wrapped(app,'imageDiskCache')
    if state!='available' or data is None: return dict(state='notObserved',events=[])
    history=data.get('operationHistory')
    if type(history) is not dict or type(history.get('processes')) is not list: return dict(state='notObserved',events=[])
    out=[]
    for process in history['processes']:
        if type(process) is not dict: continue
        for event in process.get('events',[]) if type(process.get('events')) is list else []:
            if type(event) is not dict: continue
            out.append(dict(eventID=event.get('eventID') if type(event.get('eventID')) is int else None,
                configurationGeneration=event.get('configurationGeneration') if type(event.get('configurationGeneration')) is int else None,
                reason=event.get('reason') if event.get('reason') in REASONS else 'unknown',
                trigger=event.get('trigger') if event.get('trigger') in ('foreground','background','imageLoad','manual') else 'unknown',
                state=event.get('state') if event.get('state') in ('finished','running','failed') else 'unknown',
                started=event.get('started') if type(event.get('started')) in (int,float) and math.isfinite(event['started']) else None))
    return dict(state='truncated' if history.get('historyTruncated') is True else 'available',events=out)


def _writer_channel(app,stage,channel):
    state,data=_wrapped(app,'imageDiskCache')
    if state!='available' or data is None: return dict(status='notObserved' if state in ('missing','notObserved','unavailable') else 'insufficientEvidence',reason=state)
    observation=data.get('writeObservation')
    if type(observation) is not dict or type(observation.get('epochs')) is not list: return dict(status='insufficientEvidence',reason='writerObservationMissing')
    target_mode='prevent' if stage=='prevent' else 'clean' if stage=='clean' else None
    candidates=[e for e in observation['epochs'] if type(e) is dict and e.get('mode') in ('prevent','clean','auto') and (target_mode is None or e.get('mode')==target_mode)]
    if not candidates: return dict(status='notObserved',reason='noMatchingModeEpoch')
    epoch=candidates[-1]; counts=epoch.get(channel)
    enabled=epoch.get('enabled')
    if type(enabled) is not bool: return dict(status='insufficientEvidence',reason='writerEpochMetadataInvalid')
    if type(counts) is not dict: return dict(status='insufficientEvidence',reason='writerCountsMissing')
    dropped=observation.get('droppedEpochs'); truncated=observation.get('truncated'); overflow=observation.get('overflow',False)
    if type(dropped) is not int or dropped<0 or type(truncated) is not bool or type(overflow) is not bool or truncated!=(dropped>0):
        return dict(status='insufficientEvidence',reason='writerObservationMetadataInvalid')
    values={key:counts.get('nonempty'+key.capitalize()) for key in ('attempts','blocked','allowed')}
    if any(type(v) is not int or v<0 for v in values.values()) or type(counts.get('overflow')) is not bool:
        return dict(status='insufficientEvidence',reason='writerCountsInvalid')
    totals={key:counts.get(key) for key in ('attempts','blocked','allowed')}
    if any(type(v) is not int or v<0 for v in totals.values()): return dict(status='insufficientEvidence',reason='writerCountsInvalid')
    if any(values[key]>totals[key] for key in values): return dict(status='insufficientEvidence',reason='writerCountsInvalid')
    if totals['attempts']!=totals['blocked']+totals['allowed']:
        return dict(status='insufficientEvidence',reason='writerCountsDoNotReconcile')
    if values['attempts']!=values['blocked']+values['allowed']:
        return dict(status='insufficientEvidence',reason='writerCountsDoNotReconcile')
    if not enabled or epoch['mode']=='clean':
        if totals['blocked']: return dict(status='insufficientEvidence',reason='writerModeCountsInvalid')
        if 'extended' in epoch:
            extended=epoch['extended']
            if type(extended) is not dict or type(extended.get('blocked')) is not int or extended['blocked']!=0:
                return dict(status='insufficientEvidence',reason='writerModeCountsInvalid')
    if epoch.get('identityState')!=('verified' if enabled else 'notRevalidated') or truncated or dropped>0 or overflow or counts.get('overflow') is True:
        return dict(status='insufficientEvidence',reason='identityUnverifiedOrTruncated',nonempty=values)
    if stage=='disabled':
        history=data.get('operationHistory',{}); events=[e for p in history.get('processes',[]) if type(p) is dict for e in p.get('events',[]) if type(e) is dict] if type(history) is dict else []
        return dict(status='notTriggered',reason='noPositiveNonemptyWriteAfterDisable' if any(e.get('reason')=='appDisabled' for e in events) else 'disabledEventMissing')
    if not enabled: return dict(status='insufficientEvidence',reason='identityUnverifiedOrTruncated',nonempty=values)
    if values['attempts']==0: return dict(status='notTriggered',reason='noNonemptyAttempts',mode=epoch.get('mode'),epoch=epoch.get('epoch'))
    return dict(status='observed',mode=epoch.get('mode'),epoch=epoch.get('epoch'),configuration=epoch.get('configuration'),installation=epoch.get('installation'),nonempty=values)


def _writer(app,stage):
    # Keep the historical data-channel fields, but never discard the second writer.
    writers={name:_writer_channel(app,stage,name) for name in ('data','extended')}
    result=dict(writers['data'],writers=writers)
    state,data=_wrapped(app,'imageDiskCache')
    observation=data.get('writeObservation') if state=='available' and data else None
    epochs=observation.get('epochs') if isinstance(observation,dict) else None
    represented=[name for name in writers if isinstance(epochs,list) and any(isinstance(e,dict) and name in e for e in epochs)]
    if (isinstance(observation,dict) and observation.get('schemaVersion')==3) or (app and app.get('bundle')=='com.tencent.mqq'):
        represented=['data','extended']
    observed=[name for name in represented if writers[name]['status']=='observed']
    result['coverage']=('allRepresentedWritersObserved' if represented and len(observed)==len(represented) else
                        'partialWriterEvidence' if observed else 'noPositiveWriterEvidence')
    result['representedWriters']=represented
    return result


CAPACITY_ERROR_GROUP_CAP=32
CAPACITY_ERROR_STAGES={'rootStat','rootRecheck','entryStat','entryRecheck','rootOpen','entryOpen','enumerate','closeDirectory'}
CAPACITY_ERROR_REASONS={'identityChanged','permissionDenied','readFailure','closeFailure'}
CAPACITY_ROLES={'home','group','extension'}
CAPACITY_OWNER=re.compile(r'[A-Za-z0-9][A-Za-z0-9_.-]{0,254}')


def _capacity_errors(capacity):
    # Counts belong to each root measurement; owners/roles are context sets, not
    # independently attributable copies of that root-level count.
    roots=capacity.get('roots') if type(capacity) is dict else None
    if type(roots) is not list:return dict(state='notObserved',groups=[],omittedGroups=0,omittedCount=0)
    grouped={};omitted=0;omitted_groups=0
    for root in roots[:4096]:
        if (type(root) is not dict or type(root.get('owners')) is not list or
                type(root.get('roles')) is not list or type(root.get('measurement')) is not dict):
            continue
        roles=sorted({role for role in root['roles'] if type(role) is str and role in CAPACITY_ROLES})
        owners=sorted({owner for owner in root['owners'] if type(owner) is str and CAPACITY_OWNER.fullmatch(owner)})
        measurement=root['measurement']
        errors=measurement.get('cursorErrors')
        if type(errors) is not dict or type(errors.get('errors')) is not list:continue
        detail_rows=errors['errors'][:16]
        if len(errors['errors'])>16:omitted_groups=min(2**32-1,omitted_groups+len(errors['errors'])-16)
        for error in detail_rows:
            if type(error) is not dict:continue
            stage=error.get('stage');reason=error.get('reason');domain=error.get('errorDomain')
            code=error.get('errorCode');count=error.get('count')
            if (stage not in CAPACITY_ERROR_STAGES or reason not in CAPACITY_ERROR_REASONS or domain!='posix' or
                    type(code) is not int or not 0<=code<=255 or type(count) is not int or not 1<=count<=2**32-1):
                continue
            key=(stage,reason,domain,code)
            if key in grouped:
                row=grouped[key]
                row['count']=min(2**32-1,row['count']+count)
                row['owners'].update(owners);row['roles'].update(roles)
            elif len(grouped)<CAPACITY_ERROR_GROUP_CAP:
                grouped[key]=dict(count=count,owners=set(owners),roles=set(roles))
            else:
                omitted=min(2**32-1,omitted+count);omitted_groups=min(2**32-1,omitted_groups+1)
    if len(roots)>4096:omitted_groups=min(2**32-1,omitted_groups+len(roots)-4096)
    samples=[dict(owners=sorted(value['owners']),roles=sorted(value['roles']),stage=key[0],reason=key[1],
                  errorDomain=key[2],errorCode=key[3],count=value['count'])
             for key,value in sorted(grouped.items())]
    return dict(state='partial' if omitted_groups else 'available',groups=samples,omittedGroups=omitted_groups,omittedCount=omitted)


def _actions(app):
    state,data=_wrapped(app,'imageDiskCache')
    if state!='available' or data is None: return []
    history=data.get('operationHistory')
    if type(history) is not dict or type(history.get('processes')) is not list: return []
    out=[]
    for process in history['processes']:
        if type(process) is not dict: continue
        for action in process.get('actions',[]) if type(process.get('actions')) is list else []:
            if type(action) is not dict: continue
            effect=action.get('cacheEffect'); effect=effect if type(effect) is dict else {}
            def side(key):
                value=effect.get(key); value=value if type(value) is dict else {}
                return dict(state=value.get('state') if value.get('state') in ('complete','partial','failed','notMeasured') else 'notMeasured',
                    files=value.get('files') if type(value.get('files')) is int and value['files']>=0 else None,
                    logicalBytes=value.get('logicalBytes') if type(value.get('logicalBytes')) is int and value['logicalBytes']>=0 else None)
            out.append(dict(actionID=action.get('actionID') if type(action.get('actionID')) is int else None,
                eventID=action.get('eventID') if type(action.get('eventID')) is int else None,
                state=action.get('state') if action.get('state') in ('apiCompleted','failed','running') else 'unknown',
                scope=effect.get('scope') if effect.get('scope')=='sdkFlatDirectoryEntries' else 'unknown',before=side('before'),after=side('after'),
                physicalRelease=effect.get('physicalRelease') if effect.get('physicalRelease') in ('notMeasured','measured') else 'notMeasured'))
    return out


def _cleanup(app):
    state,data=_wrapped(app,'cleanup')
    if state!='available' or data is None: return dict(state=state,rounds=[])
    history=data.get('cleanupHistory'); rounds=history.get('rounds') if type(history) is dict else None
    if type(rounds) is not list: return dict(state='unavailable',rounds=[])
    out=[]
    for row in rounds:
        if type(row) is not dict: continue
        ctx=row.get('context'); ctx=ctx if type(ctx) is dict else {}; release=row.get('releaseEvidence'); release=release if type(release) is dict else {}
        out.append(dict(roundID=row.get('roundID') if type(row.get('roundID')) is str else None,
            packageVersion=ctx.get('packageVersion') if type(ctx.get('packageVersion')) is str else None,
            mode=ctx.get('mode') if ctx.get('mode') in ('auto','prevent','clean') else 'unknown',
            enabled=ctx.get('enabled') if type(ctx.get('enabled')) is bool else None,
            bytes=row.get('bytes') if type(row.get('bytes')) is int and row['bytes']>=0 else None,
            removed=row.get('removed') if type(row.get('removed')) is int and row['removed']>=0 else None,
            failed=row.get('failed') if type(row.get('failed')) is int and row['failed']>=0 else None,
            coverageComplete=row.get('coverageComplete') if type(row.get('coverageComplete')) is bool else None,
            releaseAttempts=release.get('attempts') if type(release.get('attempts')) is int else None,
            releaseSucceeded=release.get('succeeded') if type(release.get('succeeded')) is int else None,
            physicalRelease=release.get('reclaimedPhysicalBytes') if release.get('reclaimedPhysicalBytes') in ('notMeasured','measured') else 'notMeasured'))
    return dict(state='available',rounds=out)


GURD_REASONS = frozenset('none configurationInvalid appDisabled installationUnverified installationChanged configurationChanged scopeNotAuthorized excludedOverlap scopeUnproven unsupportedHost identityMismatch sourceUnavailable sourceException hostNotReady scopeInvalid rootUnavailable rootIdentityChanged reportWriteFailed noBackgroundTime foreground expired revoked beforeSampleFailed afterSampleFailed hostException historyRejected historyInterrupted notRecorded'.split())
GURD_SAMPLES = frozenset('complete partial cancelled readError identityChanged entryLimit depthLimit timeLimit inodeLimit invalidMetadata linkEncountered closeError notRecorded'.split())
GURD_PHASES = frozenset('preparing samplingBefore submitted observed skipped cancelled interruptedAfterSubmission legacyUnknown'.split())


def _gurd_code(value, allowed):
    return value if isinstance(value,str) and value in allowed else 'unknown'


def _gurd_sample(value):
    fields=('files','logicalBytes','allocatedBytes','entries','errorCode')
    if not isinstance(value,dict) or set(value)!={'state',*fields} or not all(type(value.get(k)) is int and 0<=value[k]<=2**53-1 for k in fields):
        return 'unknown',None,None
    state=_gurd_code(value.get('state'),GURD_SAMPLES)
    if (value['errorCode']>255 or value['files']>value['entries'] or state=='unknown'
            or (state=='complete' and value['errorCode']) or (state=='notRecorded' and any(value[k] for k in fields))):
        return 'unknown',None,None
    return state,value['entries'],value['errorCode']


def _gurd(app,key='gurdCache'):
    component=app.get(key) if isinstance(app,dict) else None
    if isinstance(component,str):
        state='historyDetailUnavailable' if component=='available' else _gurd_code(component,('missing','notObserved','unavailable','invalid','unreadable'))
        return dict(state=state,operations=[])
    if isinstance(component,dict) and component.get('state')=='available' and component.get('detailOmitted') and 'data' not in component:
        return dict(state='historyDetailUnavailable',operations=[])
    state,data=_wrapped(app,key)
    if state!='available' or data is None:
        return dict(state=_gurd_code(state,('missing','notObserved','unavailable','invalid','unreadable')),operations=[])
    operations=data.get('operations')
    if operations is None and (component.get('detailScope') in ('budgetSummary','technicalSummary') or component.get('omittedHistoryDetail') is True):
        return dict(state='historyDetailUnavailable',operations=[])
    if type(operations) is not list or len(operations)>16:return dict(state='invalid',operations=[])
    out=[]
    for operation in operations:
        if type(operation) is not dict:return dict(state='invalid',operations=[])
        proof=operation.get('scopeProof');proof=proof if type(proof) is dict else {}
        runtime=operation.get('runtimeInfo');runtime=runtime if type(runtime) is dict else {}
        before,entries,code=_gurd_sample(operation.get('before'))
        after,after_entries,after_code=_gurd_sample(operation.get('after'))
        op_phase=_gurd_code(operation.get('phase'),GURD_PHASES)
        reason=_gurd_code(operation.get('reason'),GURD_REASONS)
        submission=_gurd_code(operation.get('submission'),('submitted','enteredUnknown','notSubmitted','notRecorded'))
        sampling='unknown'
        if op_phase=='skipped' and submission=='notSubmitted' and after=='notRecorded':
            if before=='notRecorded' and reason in ('unsupportedHost','identityMismatch','scopeUnproven'):
                sampling='notStarted'
            elif before not in ('complete','unknown','notRecorded') and reason=='beforeSampleFailed':
                sampling='beforeIncomplete'
        elif (op_phase=='interruptedAfterSubmission' and submission=='submitted' and before=='complete'
              and after not in ('unknown','complete','notRecorded') and reason=='afterSampleFailed'):
            sampling='afterIncomplete'
        elif op_phase=='observed' and submission=='submitted' and before==after=='complete' and reason=='none':
            sampling='bothComplete'
        version=runtime.get('packageVersion')
        out.append(dict(event=operation.get('event') if type(operation.get('event')) is int else None,
            phase=op_phase,reason=reason,submission=submission,sampling=sampling,
            scopeState=_gurd_code(proof.get('state'),('complete','scopeUnproven','identityMismatch','notRecorded')),
            candidateCount=proof.get('candidateCount') if type(proof.get('candidateCount')) is int and proof['candidateCount']>=0 else None,
            beforeState=before,beforeEntries=entries,beforeErrorCode=code,afterState=after,afterEntries=after_entries,afterErrorCode=after_code,
            producerVersion=version if _valid_package_version(version) else None))
    result=dict(state='savedObservation',operations=out)
    omitted=data.get('earlierOperationsOmitted')
    if type(omitted) is int and 0<=omitted<=16:
        result['earlierOperationsOmitted']=omitted
    return result


def gurd_from_phone_report(report):
    snapshot=report.get('savedAfter')
    _need(isinstance(snapshot,dict) and isinstance(snapshot.get('apps'),list),'phoneSavedAfterShape')
    apps=[app for app in snapshot['apps'] if isinstance(app,dict) and app.get('bundle')==TARGETS[0][1]]
    _need(len(apps)<=1,'phaseDuplicateBundleInSource')
    return _gurd(apps[0] if apps else None,'gurd')


def _phone_cleanup_rows(app):
    state,data=_wrapped(app,'cleanup')
    if state=='missing':return {}
    if state!='available' or ('cleanupHistory' in data)==('cleanupSummary' in data):return None
    compact='cleanupSummary' in data
    history=data['cleanupSummary' if compact else 'cleanupHistory']
    if type(history) is not dict:return None
    if history.get('state')=='notRecorded' and 'rounds' not in history:return {}
    schema=history.get('sourceSchemaVersion' if compact else 'schemaVersion')
    rounds=history.get('rounds')
    if (history.get('state')!='recorded' or type(schema) is not int or schema!=1 or
            type(rounds) is not list or len(rounds)>(2 if compact else 16)):return None
    omitted=history.get('earlierRoundsOmitted',0)
    truncated=history.get('truncatedCount')
    if (type(history.get('capacity')) is not int or history['capacity']!=16 or
            type(omitted) is not int or not 0<=omitted<=14 or (omitted and (not compact or len(rounds)!=2)) or
            type(truncated) is not int or truncated<0 or (truncated and omitted+len(rounds)!=16)):return None
    result={}
    for row in rounds:
        if type(row) is not dict or not _phone_timestamp(row.get('finishedAt')):return None
        key=row.get('roundID')
        if type(key) is not str or not re.fullmatch(r'[A-Za-z0-9._+-]{1,128}',key) or key in result:return None
        if type(row.get('endReason')) is not int or not 1<=row['endReason']<=6:return None
        evidence=row.get('releaseEvidence',{})
        if type(evidence) is not dict or evidence.get('state')=='recording':return None
        result[key]=row
    return result


def _phone_cleanup_producers(report):
    # 仅统计两次快照之间新出现的终态轮次。状态刷新时间不能代替结束时间。
    unknown=dict(state='unavailable')
    tool=report.get('toolVersion')
    finished=report.get('finishedAt')
    if (not _valid_package_version(tool) or report.get('phase')!='finished' or
            report.get('state') not in ('complete','partial') or not _phone_timestamp(finished)):return unknown
    snapshots=[]
    for name in ('savedBefore','savedAfter'):
        snap=report.get(name)
        if (type(snap) is not dict or snap.get('state')!='complete' or type(snap.get('apps')) is not list or
                not _phone_timestamp(snap.get('capturedAt'))):return unknown
        count=len(snap['apps'])
        if any(type(snap.get(k,n)) is not int or snap.get(k,n)!=n for k,n in [('omittedApps',0),('requestedApps',count)]):return unknown
        apps={}
        for app in snap['apps']:
            bundle=app.get('bundle') if type(app) is dict else None
            if type(bundle) is not str or not BUNDLE.fullmatch(bundle) or bundle in apps:return unknown
            apps[bundle]=app
        snapshots.append((snap['capturedAt'],apps))
    (start,before),(end,after)=snapshots
    if not start<end<=finished:return unknown
    versions={}
    skipped=unattributed=observed=0
    bundles=before.keys() | after.keys()
    for bundle in bundles:
        previous=_phone_cleanup_rows(before.get(bundle))
        latest=_phone_cleanup_rows(after.get(bundle))
        if previous is None or latest is None:
            skipped+=1
            continue
        found=False
        for key in latest.keys()-previous.keys():
            row=latest[key]
            when=row.get('finishedAt')
            if not start<when<=end:continue
            found=True
            context=row.get('context')
            producer=context.get('packageVersion') if type(context) is dict and context.get('state')=='recorded' else None
            if _valid_package_version(producer):versions[producer]=versions.get(producer,0)+1
            else:unattributed+=1
        observed+=int(found)
    matched=versions.get(tool,0)
    return dict(state='observed' if observed else 'notObserved',toolVersion=tool,versions=versions,
                matchingRounds=matched,differentRounds=sum(versions.values())-matched,unknownVersionRounds=unattributed,
                appsWithNewRounds=observed,comparedApps=len(bundles)-skipped,uncomparedApps=skipped,
                scope='retainedTerminalRounds',effectVerification='notPerformed')


def _phone_summary(report, digest, *, gurd_only):
    if __package__:
        from .gurd_operation_pair import analyze as analyze_gurd_pair
        from .mihome_image_recovery import analyze as analyze_mihome, analyze_qq, analyze_baidu
    else:
        from gurd_operation_pair import analyze as analyze_gurd_pair
        from mihome_image_recovery import analyze as analyze_mihome, analyze_qq, analyze_baidu
    try:
        history=gurd_from_phone_report(report)
    except ValueError as error:
        if gurd_only or str(error) not in ('phoneSavedAfterShape','phaseDuplicateBundleInSource'):
            raise
        # 抖音快照损坏时，米家仍可使用同一报告中的独立时间线。
        history=dict(state='invalid',operations=[])
    result=dict(schemaVersion=1,scope='savedAfterGurdHistory' if gurd_only else 'savedPhoneEvidence',
                effectVerification='notPerformed',sourceSHA256=digest,gurd=history,newOperationPair=analyze_gurd_pair(report))
    if not gurd_only:
        result['cleanupProducers']=_phone_cleanup_producers(report)
        result['miHomeImageRecovery']=analyze_mihome(report)
        result['qqQMusicImageRecovery']=analyze_qq(report)
        result['baiduOrdinaryImageRecovery']=analyze_baidu(report)
    return result


def _host(app):
    state,data=_wrapped(app,'hostObserved')
    if state!='available' or data is None: return dict(state=state,producerVersion=None,updated=None)
    inner=data.get('data') if type(data.get('data')) is dict else {}; runtime=inner.get('runtimeInfo') if type(inner.get('runtimeInfo')) is dict else {}; updated=inner.get('updated')
    return dict(state='available',producerVersion=runtime.get('packageVersion') if type(runtime.get('packageVersion')) is str else None,
        updated=updated if type(updated) in (int,float) and math.isfinite(updated) else None)


def _outcome(stage,writer,capacity,present):
    if not present: return 'notObserved'
    if stage=='disabled': return 'insufficientEvidence'
    if stage=='prevent' and writer['status'] in ('observed','notTriggered'):
        counts=writer.get('nonempty',dict(attempts=0,blocked=0,allowed=0))
        if counts['attempts']==0: return 'insufficientEvidence'
        return 'passed' if counts['allowed']==0 and counts['blocked']==counts['attempts'] else 'failed'
    if stage=='clean' and writer['status']=='observed': return 'passed' if writer['nonempty']['allowed']>0 else 'failed'
    return writer['status']


def _writer_outcomes(stage,writer,capacity,present):
    channels=writer['writers']
    outcomes={name:_outcome(stage,row,capacity,present) for name,row in channels.items()}
    represented=writer['representedWriters']
    if stage=='disabled' or not represented: return _outcome(stage,writer,capacity,present),outcomes
    values=[outcomes[name] for name in represented]
    if all(value=='passed' for value in values): return 'passed',outcomes
    if all(value==values[0] for value in values): return values[0],outcomes
    # One writer's successful signal does not prove another writer was exercised.
    return 'insufficientEvidence',outcomes


def analyze_phase_reports(sources,*,bundles=None):
    """sources are (stage,path[,expected_sha256]); read-only fixed-field projection."""
    targets=tuple(bundle for _,bundle in TARGETS) if bundles is None else tuple(bundles)
    _need(len(targets)==5 and len(set(targets))==5 and all(type(x) is str and BUNDLE.fullmatch(x) for x in targets),'phaseDuplicateBundle')
    _need(type(sources) in (tuple,list) and 1<=len(sources)<=16,'phaseSources')
    loaded={}
    for spec in sources:
        _need(type(spec) in (tuple,list) and len(spec) in (2,3),'phaseSourceSpec'); stage,path=spec[:2]; pin=spec[2] if len(spec)==3 else None
        _need(type(stage) is str and stage in STAGES,'phaseStage'); _need(stage not in loaded,'phaseDuplicateStage')
        data,apps,digest=_read(path)
        if pin is not None: _need(type(pin) is str and SHA.fullmatch(pin) and pin==digest,'phaseSourceSHA')
        cap=data.get('capacityMeasurement'); cap=cap if type(cap) is dict else {}
        _need(type(cap.get('state','notMeasured')) is str,'phaseCapacity')
        collection=data['collection']; loaded[stage]=dict(path=Path(path).name,sha256=digest,generatedAt=data['generatedAt'],
            observation='savedRecords' if collection.get('mode')=='savedRecords' else 'unknown',rescanned=collection['rescanned'],
            capacityState=cap.get('state','notMeasured'),freshness=cap.get('freshness','unknown'),installationMatch=cap.get('installationMatch','unknown'),capacityErrors=_capacity_errors(cap),apps=apps)
    result=[]
    for name,bundle in TARGETS:
        if bundle not in targets: continue
        stage_rows={}
        for stage,source in loaded.items():
            app=source['apps'].get(bundle); writer=_writer(app,stage); present=app is not None
            outcome,writer_outcomes=_writer_outcomes(stage,writer,source['capacityState'],present)
            stage_rows[stage]=dict(outcome=outcome,writerOutcomes=writer_outcomes,observation=source['observation'],rescanned=source['rescanned'],
                capacityState=source['capacityState'],freshness=source['freshness'],installationMatch=source['installationMatch'],writer=writer,
                events=_events(app),actions=_actions(app),cleanup=_cleanup(app),gurd=_gurd(app),hostObserved=_host(app))
        result.append(dict(name=name,bundle=bundle,stages=stage_rows))
    return dict(schemaVersion=1,scope='fixedFieldSavedPhaseNormalization',validationScope='savedReportFieldsOnly',effectVerification='notPerformed',
        executionAvailable=False,deletionAuthorized=False,sources={stage:{k:v for k,v in source.items() if k!='apps'} for stage,source in loaded.items()},apps=result)


def _parse_stage(value):
    parts=value.split('=',2); _need(len(parts) in (2,3),'phaseStageArgument'); return tuple(parts)


def main(argv=None):
    parser=argparse.ArgumentParser(description='在开发侧读取一份独立手机报告或多份阶段报告。')
    inputs=parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument('--stage',action='append',metavar='NAME=JSON[=SHA256]')
    inputs.add_argument('--phone-report',type=Path,metavar='REPORT.JSON',help='一次判读抖音 Gurd 连续轮次和米家同一图片缓存对象的限写与关闭转发。')
    inputs.add_argument('--phone-gurd',type=Path,metavar='REPORT.JSON',help='读取独立手机报告中抖音最后一次保存的 Gurd 轮次。')
    parser.add_argument('--output',type=Path,help='新 JSON 路径；已存在时拒绝覆盖。')
    args=parser.parse_args(argv)
    try:
        if args.phone_report or args.phone_gurd:
            report,digest=_read_json(args.phone_report or args.phone_gurd)
            result=_phone_summary(report,digest,gurd_only=args.phone_gurd is not None)
        else:
            result=analyze_phase_reports([_parse_stage(item) for item in args.stage])
        encoded=(json.dumps(result,ensure_ascii=False,indent=2,sort_keys=True)+'\n').encode('utf-8')
        if args.output:
            with args.output.open('xb') as handle: handle.write(encoded)
            print(json.dumps(dict(state='normalized',output=str(args.output),sha256=hashlib.sha256(encoded).hexdigest()),ensure_ascii=False))
        else: sys.stdout.buffer.write(encoded)
    except (OSError,ValueError,UnicodeError) as error:
        print(json.dumps(dict(state='normalizationFailed',error=str(error)),ensure_ascii=False),file=sys.stderr); return 2
    return 0

if __name__=='__main__': raise SystemExit(main())
