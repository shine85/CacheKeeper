"""Regression tests for fixed-field normalization of saved collection stages."""
import json
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'scripts'))
sys.path.insert(0,str(ROOT))
import device_collection_phase_report as phase
BUNDLES=('com.ss.iphone.ugc.Aweme','com.tencent.mqq','com.baidu.netdisk','com.360buy.jdmobile','app.swiftgram.ios')
def make_report(bundle,mode,attempts,blocked,allowed,enabled=True,identity='verified',reason='none'):
    writer=dict(epochs=[dict(epoch=2,configuration=2,installation=1,mode=mode,enabled=enabled,identityState=identity,data=dict(nonemptyAttempts=attempts,nonemptyBlocked=blocked,nonemptyAllowed=allowed,attempts=attempts,blocked=blocked,allowed=allowed,overflow=False))],truncated=False,droppedEpochs=0,overflow=False)
    app=dict(bundle=bundle,name='SECRET_NAME',version='1',build='2',imageDiskCache=dict(state='available',data=dict(state='disabled' if not enabled else 'available',writeObservation=writer,operationHistory=dict(historyTruncated=False,processes=[dict(events=[dict(reason=reason,trigger='imageLoad',state='finished',eventID=1,started=11,configurationGeneration=2)],actions=[])]))),cleanup=dict(state='available',data=dict(cleanupHistory=dict(rounds=[]))),hostObserved=dict(state='available',data=dict(data=dict(runtimeInfo=dict(packageVersion='0.7.2-216.1'),updated=1))))
    return dict(schemaVersion=2,generatedAt=20,environment=dict(pluginVersion='0.7.2-217.1'),collection=dict(mode='savedRecords',rescanned=False),capacityMeasurement=dict(state='partial',freshness='savedObservationUnverified',installationMatch='notRevalidatedAtExport',sourceSampledAt=1),apps=[app])
class PhaseTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(prefix='phase-',dir=ROOT/'tmp');self.addCleanup(self.tmp.cleanup);self.root=Path(self.tmp.name)
    def write(self,name,value):
        path=self.root/(name+'.json');path.write_text(json.dumps(value),encoding='utf-8');return path
    def test_phone_cleanup_producers_use_new_terminal_rounds_only(self):
        def row(key, when, version):
            return dict(roundID=key, finishedAt=when, endReason=2, removed=3, bytes=40, coverageComplete=True,
                        context=dict(state='recorded', packageVersion=version, mode='clean'))
        def app(name, rounds, compact=False):
            key='cleanupSummary' if compact else 'cleanupHistory'
            schema='sourceSchemaVersion' if compact else 'schemaVersion'
            history={schema:1,'rounds':rounds,'state':'recorded','capacity':16,'truncatedCount':0}
            return dict(bundle=name, cleanup=dict(state='available',data={key:history,'updated':110,
                        'cleanupContext':dict(packageVersion='0.7.2-300.1')}))
        old=row('OLD_PRIVATE_ID',103,'0.7.2-300.1')
        new=row('NEW_PRIVATE_ID',108,'0.7.2-272.1')
        current=row('current',110,'0.7.2-300.1')
        report=dict(toolVersion='0.7.2-300.1',phase='finished',state='partial',finishedAt=111,
            savedBefore=dict(state='complete',capturedAt=100,apps=[app('example.one',[old]),app('example.two',[])]),
            savedAfter=dict(state='complete',capturedAt=110,apps=[app('example.one',[old,new],True),app('example.two',[current,row('late',111,'0.7.2-300.1')])]))
        def check():return phase._phone_summary(report,'a'*64,gurd_only=False)['cleanupProducers']
        observed=check()
        self.assertEqual(observed['versions'],{'0.7.2-272.1':1,'0.7.2-300.1':1})
        self.assertEqual((observed['matchingRounds'],observed['differentRounds'],observed['appsWithNewRounds']),(1,1,2))
        self.assertEqual((observed['comparedApps'],observed['uncomparedApps']),(2,0))
        self.assertNotIn('PRIVATE_ID',json.dumps(observed))
        self.assertNotIn('example.',json.dumps(observed))
        for field,value in [('phase','observing'),('state','running'),('finishedAt',109)]:
            with self.subTest(field=field):
                self.assertEqual(phase._phone_cleanup_producers({**report,field:value})['state'],'unavailable')
        for field,value in [('state','partial'),('omittedApps',1),('requestedApps',3)]:
            with self.subTest(field=field):
                snap={**report['savedAfter'],field:value}
                self.assertEqual(phase._phone_cleanup_producers({**report,'savedAfter':snap})['state'],'unavailable')
        for record in [{**new,'endReason':False},{**new,'endReason':7},{**new,'roundID':'bad id'},
                       {**new,'releaseEvidence':{'state':'recording'}}]:
            report['savedAfter']['apps'][0]=app('example.one',[record])
            self.assertEqual(check()['uncomparedApps'],1)
        report['savedAfter']['apps'][0]=app('example.one',[new],True)
        report['savedAfter']['apps'][0]['cleanup']['data']['cleanupSummary']['earlierRoundsOmitted']=17
        self.assertEqual(check()['uncomparedApps'],1)
        for invalid in [False,None,'108',float('nan'),0]:
            report['savedAfter']['apps'][0]=app('example.one',[row('invalid',invalid,'0.7.2-272.1')])
            self.assertEqual(check()['uncomparedApps'],1)
            self.assertEqual(check()['matchingRounds'],1)
        report['savedAfter']['apps'][0]=app('example.one',[new,new])
        self.assertEqual(check()['differentRounds'],0)
        self.assertEqual(check()['uncomparedApps'],1)
        report['savedAfter']['apps'][0]['cleanup']['data']={'latestCleanupRound':new}
        self.assertEqual(check()['uncomparedApps'],1)
        report['savedAfter']['apps'][0]=app('example.one',[row('bad',104,'PRIVATE_ID')])
        self.assertEqual(check()['unknownVersionRounds'],1)
        self.assertNotIn('PRIVATE_ID',json.dumps(check()))
        report['savedBefore']['apps']=[app('example.one',[]),app('example.one',[])]
        self.assertEqual(check()['state'],'unavailable')
        report['savedBefore']['apps'].pop()
        report['savedBefore']['capturedAt']=110
        self.assertEqual(check()['state'],'unavailable')

    def test_phone_report_cli_reads_both_behaviors_from_one_file(self):
        from tests.test_gurd_operation_pair import report as gurd_fixture
        from tests.test_mihome_image_recovery import report as mihome_fixture
        raw=gurd_fixture()
        mi=mihome_fixture()
        raw.update(startedAt=995,stateTimeline=mi['stateTimeline'],processWindow=mi['processWindow'])
        raw['savedBefore']['capturedAt']=mi['savedBefore']['capturedAt']
        for stage in ('savedBefore','savedAfter'):
            raw[stage]['apps'].extend(mi[stage]['apps'])
        raw['capacity']['applicationMetadata'].extend(mi['capacity']['applicationMetadata'])
        raw['privateNote']='PRIVATE_TEST_SENTINEL'
        command=[sys.executable,'-B',str(ROOT/'scripts/device_collection_phase_report.py')]
        def run(option,source):
            process=subprocess.run([*command,option,str(source)],capture_output=True,timeout=15)
            self.assertEqual(process.returncode,0,process.stderr)
            self.assertNotIn(b'PRIVATE_TEST_SENTINEL',process.stdout)
            return json.loads(process.stdout)
        source=self.write('one-session',raw)
        result=run('--phone-report',source)
        self.assertEqual(result['sourceSHA256'],hashlib.sha256(source.read_bytes()).hexdigest())
        self.assertEqual(result['miHomeImageRecovery'],dict(scope='miHomeImageSDKSameOwner',state='observed',
                         reason='sameOwnerNonemptyBlockedThenForwarded',diskPersistence='notMeasured'))
        self.assertEqual(result['newOperationPair']['reason'],'twoNewConsecutiveSubmittedAndMeasured')
        self.assertEqual(result['newOperationPair']['physicalReclaim'],'notMeasured')
        old=run('--phone-gurd',source)
        self.assertEqual(set(old),{'schemaVersion','scope','effectVerification','sourceSHA256','gurd','newOperationPair'})
        self.assertEqual(old['scope'],'savedAfterGurdHistory')
        self.assertEqual(old['gurd'],result['gurd'])
        raw['savedAfter']['apps'].append(raw['savedAfter']['apps'][0])
        ambiguous=run('--phone-report',self.write('duplicate-host',raw))
        self.assertEqual(ambiguous['gurd']['state'],'invalid')
        self.assertNotEqual(ambiguous['newOperationPair']['state'],'observed')
        self.assertEqual(ambiguous['miHomeImageRecovery'],result['miHomeImageRecovery'])
        raw['savedAfter']['apps'].pop()
        for sample in raw['stateTimeline']['samples']:
            sample['data'].pop('ownerWriteEvidence')
        before=raw['savedBefore']['apps'][1]['image']['data']
        before.pop('ownerWriteEvidence')
        raw['savedAfter']['apps'][0]['gurd']['data']['operations']=raw['savedBefore']['apps'][0]['gurd']['data']['operations']
        archive=run('--phone-report',self.write('old-history',raw))
        self.assertEqual(archive['newOperationPair']['state'],'insufficient')
        self.assertEqual(archive['miHomeImageRecovery']['reason'],'ownerEvidenceUnavailable')
    def test_gurd_skipped_and_truncated_samples_keep_distinct_evidence(self):
        missing=dict(state='notRecorded',entries=0,files=0,logicalBytes=0,allocatedBytes=0,errorCode=0)
        refused=dict(event=37,phase='skipped',reason='unsupportedHost',submission='notSubmitted',
                     scopeProof=dict(state='scopeUnproven',candidateCount=0),before=missing,after=missing,
                     runtimeInfo=dict(packageVersion='0.7.2-238.1'))
        limited=dict(refused,event=2,reason='beforeSampleFailed',before=dict(state='timeLimit',entries=5066,
                     files=3548,logicalBytes=272287950,allocatedBytes=281485312,errorCode=0),
                     scopeProof=dict(state='notRecorded',source='legacyReceiptV1'))
        unknown=dict(refused,phase='legacyUnknown',reason='notRecorded',submission='notRecorded')
        component=dict(state='available',data=dict(state='idle',reason='foreground',operations=[limited,refused,unknown]))
        app=dict(bundle=BUNDLES[0],gurd=component)
        normalized=phase.gurd_from_phone_report(dict(savedAfter=dict(apps=[app])))
        timeout,skipped,archived=normalized['operations']
        self.assertEqual((timeout['reason'],timeout['sampling'],timeout['beforeState'],timeout['beforeEntries']),
                         ('beforeSampleFailed','beforeIncomplete','timeLimit',5066))
        self.assertEqual((skipped['reason'],skipped['sampling'],skipped['producerVersion']),
                         ('unsupportedHost','notStarted','0.7.2-238.1'))
        self.assertEqual((archived['phase'],archived['sampling'],archived['submission']),
                         ('legacyUnknown','unknown','notRecorded'))
        app['gurd']=dict(state='available',detailOmitted='reportByteLimit')
        self.assertEqual(phase.gurd_from_phone_report(dict(savedAfter=dict(apps=[app])))['state'],'historyDetailUnavailable')
        app['gurd']=dict(state='available',data=dict(operations=[dict(refused,before=dict(missing,entries=8))]))
        self.assertEqual(phase.gurd_from_phone_report(dict(savedAfter=dict(apps=[app])))['operations'][0]['sampling'],'unknown')
        partial=dict(refused,phase='interruptedAfterSubmission',reason='afterSampleFailed',submission='submitted',
                     before=dict(missing,state='complete'),after=dict(missing,state='readError',errorCode=13))
        app['gurd']=dict(state='available',detailOmitted='reportByteLimit',data=dict(operations=[partial],earlierOperationsOmitted=15))
        compact=phase.gurd_from_phone_report(dict(savedAfter=dict(apps=[app])))
        self.assertEqual(compact['earlierOperationsOmitted'],15)
        self.assertEqual((compact['operations'][0]['sampling'],compact['operations'][0]['afterErrorCode']),('afterIncomplete',13))
    def test_capacity_error_summary_preserves_eperm_without_paths_and_keeps_partial(self):
        data=make_report('com.baidu.netdisk','clean',0,0,0)
        music='com.apple.Music';capacity=data['capacityMeasurement']
        capacity.update(state='partial',totalRoots=1,completedRoots=0,failedRoots=1,entries=[dict(bundle=music,rootIds=[1065],state='registered')])
        capacity['roots']=[dict(id=1065,owners=[music],roles=['group'],measurement=dict(state='partial',logicalBytes=0,allocatedBytes=0,entries=0,nodes=[],
            cursorErrors=dict(enumerationErrors=0,statErrors=1,omittedErrorCount=0,errorsTruncated=False,
                errors=[dict(stage='entryStat',reason='permissionDenied',errorDomain='posix',errorCode=1,count=1,path='/private/MUST_NOT_EXPORT')])))]
        result=phase.analyze_phase_reports([('prevent',self.write('capacity-eperm',data))],bundles=BUNDLES)
        stage=next(row for row in result['apps'] if row['bundle']=='com.baidu.netdisk')['stages']['prevent']
        self.assertEqual(stage['capacityState'],'partial')
        self.assertEqual(result['sources']['prevent']['capacityErrors'],dict(state='available',omittedGroups=0,omittedCount=0,groups=[dict(
            owners=[music],roles=['group'],stage='entryStat',reason='permissionDenied',errorDomain='posix',errorCode=1,count=1)]))
        self.assertNotIn('/private/',json.dumps(result));self.assertNotIn('1065',json.dumps(result))

    def test_capacity_error_summary_is_bounded_and_whitelists_fields(self):
        music='com.apple.Music';data=make_report('com.baidu.netdisk','clean',0,0,0);capacity=data['capacityMeasurement']
        capacity['roots']=[dict(id=1,owners=[music],roles=['group'],measurement=dict(cursorErrors=dict(errors=[
            dict(stage='entryStat',reason='permissionDenied',errorDomain='posix',errorCode=1,count=1,path='private'),
            dict(stage='secretStage',reason='permissionDenied',errorDomain='posix',errorCode=1,count=1)])))]
        result=phase.analyze_phase_reports([('prevent',self.write('capacity-whitelist',data))],bundles=BUNDLES)
        stage=next(row for row in result['apps'] if row['bundle']=='com.baidu.netdisk')['stages']['prevent']
        self.assertEqual(len(result['sources']['prevent']['capacityErrors']['groups']),1);self.assertNotIn('path',json.dumps(result['sources']['prevent']['capacityErrors']))
        summary=phase._capacity_errors(dict(roots=[dict(owners=[music],roles=['group'],measurement=dict(cursorErrors=dict(errors=[
            dict(stage='entryStat',reason='permissionDenied',errorDomain='posix',errorCode=i,count=1)]))) for i in range(40)]))
        self.assertEqual(len(summary['groups']),phase.CAPACITY_ERROR_GROUP_CAP)
        self.assertEqual(summary['state'],'partial');self.assertEqual(summary['omittedGroups'],8);self.assertEqual(summary['omittedCount'],8)

    def test_capacity_error_count_is_reported_once_for_owner_and_role_sets(self):
        errors=[dict(stage='entryStat',reason='permissionDenied',errorDomain='posix',errorCode=1,count=7)]
        roots=[
            dict(id='PRIVATE_ROOT_A',owners=['com.apple.Music','com.apple.MobileSMS'],roles=['group','extension'],measurement=dict(cursorErrors=dict(errors=errors))),
            dict(id='PRIVATE_ROOT_B',owners=['com.apple.Music','com.apple.MobileSMS'],roles=['group','extension'],measurement=dict(cursorErrors=dict(errors=errors))),
        ]
        summary=phase._capacity_errors(dict(roots=roots))
        self.assertEqual(summary['groups'],[dict(owners=['com.apple.MobileSMS','com.apple.Music'],roles=['extension','group'],
            stage='entryStat',reason='permissionDenied',errorDomain='posix',errorCode=1,count=14)])
        encoded=json.dumps(summary)
        self.assertNotIn('PRIVATE_ROOT',encoded)
        self.assertNotIn('root',encoded.lower())

    def test_prevent_requires_nonempty_attempts_and_zero_allowed(self):
        for attempts,blocked,allowed,expected in ((0,0,0,'insufficientEvidence'),(3,3,0,'passed'),(3,2,1,'failed')):
            with self.subTest(attempts=attempts,blocked=blocked,allowed=allowed):
                path=self.write('prevent-%d-%d-%d'%(attempts,blocked,allowed),make_report('com.baidu.netdisk','prevent',attempts,blocked,allowed))
                result=phase.analyze_phase_reports([('prevent',path)],bundles=BUNDLES)
                row=next(app for app in result['apps'] if app['bundle']=='com.baidu.netdisk')
                self.assertEqual(row['stages']['prevent']['outcome'],expected)

    def test_three_stage_writer_signals_and_disabled_not_triggered(self):
        paths=[self.write('p',make_report('com.baidu.netdisk','prevent',30,29,1)),self.write('c',make_report('com.baidu.netdisk','clean',31,0,31)),self.write('d',make_report('com.baidu.netdisk','clean',0,0,0,False,'notRevalidated','appDisabled'))]
        result=phase.analyze_phase_reports([('prevent',paths[0]),('clean',paths[1]),('disabled',paths[2])],bundles=BUNDLES)
        baidu=next(x for x in result['apps'] if x['bundle']=='com.baidu.netdisk')['stages']
        self.assertEqual(baidu['prevent']['writer']['nonempty'],dict(attempts=30,blocked=29,allowed=1))
        self.assertEqual(baidu['clean']['writer']['nonempty'],dict(attempts=31,blocked=0,allowed=31))
        self.assertEqual(baidu['disabled']['writer']['status'],'notTriggered')
        self.assertEqual(baidu['disabled']['outcome'],'insufficientEvidence')
        self.assertEqual(result['apps'][0]['stages']['prevent']['outcome'],'notObserved')
        self.assertNotIn('SECRET_NAME',json.dumps(result))
    def test_async_writer_evidence_is_retained_without_claiming_full_writer_coverage(self):
        for stage,mode,blocked,allowed in [('prevent','prevent',1,0),('clean','clean',0,1)]:
            with self.subTest(stage=stage):
                report=make_report('com.tencent.mqq',mode,0,0,0)
                epoch=report['apps'][0]['imageDiskCache']['data']['writeObservation']['epochs'][0]
                epoch['extended']=dict(attempts=1,blocked=blocked,allowed=allowed,nonemptyAttempts=1,
                    nonemptyBlocked=blocked,nonemptyAllowed=allowed,overflow=False)
                # A synchronous image object has no known byte length, but its call is recorded.
                epoch['data'].update(attempts=1,blocked=blocked,allowed=allowed)
                path=self.write(stage,report)
                row=next(x for x in phase.analyze_phase_reports([(stage,path)])['apps'] if x['bundle']=='com.tencent.mqq')['stages'][stage]
                self.assertEqual(row['writer']['writers']['data']['status'],'notTriggered')
                self.assertEqual(row['writer']['writers']['extended']['status'],'observed')
                self.assertEqual(row['writer']['writers']['extended']['nonempty'],dict(attempts=1,blocked=blocked,allowed=allowed))
                self.assertEqual(row['writer']['coverage'],'partialWriterEvidence')
                self.assertEqual(row['outcome'],'insufficientEvidence')
                self.assertEqual(row['writerOutcomes']['extended'],'passed')
    def test_async_writer_invalid_counts_cannot_hide_behind_valid_sync_counts(self):
        report=make_report('com.tencent.mqq','prevent',1,1,0)
        report['apps'][0]['imageDiskCache']['data']['writeObservation']['epochs'][0]['extended']=dict(
            attempts=1,blocked=1,allowed=1,nonemptyAttempts=1,nonemptyBlocked=1,nonemptyAllowed=0,overflow=False)
        path=self.write('invalid-extended',report)
        row=next(x for x in phase.analyze_phase_reports([('prevent',path)])['apps'] if x['bundle']=='com.tencent.mqq')['stages']['prevent']
        self.assertEqual(row['writer']['writers']['extended']['status'],'insufficientEvidence')
        self.assertEqual(row['outcome'],'insufficientEvidence')
        report['apps'][0]['imageDiskCache']['data']['writeObservation']['epochs'][0].pop('data')
        report['apps'][0]['imageDiskCache']['data']['writeObservation']['epochs'][0]['extended']['allowed']=0
        path=self.write('missing-sync',report)
        row=next(x for x in phase.analyze_phase_reports([('prevent',path)])['apps'] if x['bundle']=='com.tencent.mqq')['stages']['prevent']
        self.assertEqual(row['outcome'],'insufficientEvidence')
    def test_portable_phase_fixtures_have_pinned_hashes_and_reproduce_counts(self):
        base=ROOT/'tests/fixtures/collection-phases'
        manifest=json.loads((base/'manifest.json').read_text(encoding='utf-8'))
        result=phase.analyze_phase_reports([(stage,base/item['file'],item['sha256']) for stage,item in manifest.items()])
        stages=next(x for x in result['apps'] if x['bundle']=='com.baidu.netdisk')['stages']
        self.assertEqual(stages['prevent']['writer']['nonempty'],dict(attempts=30,blocked=29,allowed=1))
        self.assertEqual(stages['clean']['writer']['nonempty'],dict(attempts=31,blocked=0,allowed=31))
        self.assertEqual(stages['disabled']['outcome'],'insufficientEvidence')
        self.assertFalse(result['executionAvailable'])
        self.assertFalse(stages['prevent']['rescanned'])
        douyin=next(x for x in result['apps'] if x['bundle']=='com.ss.iphone.ugc.Aweme')['stages']['prevent']['gurd']
        self.assertEqual(douyin['state'],'savedObservation')
        self.assertTrue(any(op['reason']=='scopeUnproven' and op['submission']=='notSubmitted' for op in douyin['operations']))
    def test_hash_stage_and_bundle_validation(self):
        p=self.write('x',make_report('com.baidu.netdisk','prevent',1,1,0))
        with self.assertRaisesRegex(ValueError,'phaseDuplicateStage'):phase.analyze_phase_reports([('prevent',p),('prevent',p)],bundles=BUNDLES)
        with self.assertRaisesRegex(ValueError,'phaseDuplicateBundle'):phase.analyze_phase_reports([('prevent',p)],bundles=('a','a','b','c','d'))
        with self.assertRaisesRegex(ValueError,'phaseSourceSHA'):phase.analyze_phase_reports([('prevent',p,'0'*64)],bundles=BUNDLES)
    def test_unverified_or_overflow_epoch_is_insufficient(self):
        data=make_report('com.baidu.netdisk','prevent',30,30,0,identity='notRevalidated');data['apps'][0]['imageDiskCache']['data']['writeObservation']['epochs'][0]['data']['overflow']=True
        p=self.write('x',data);w=next(x for x in phase.analyze_phase_reports([('prevent',p)],bundles=BUNDLES)['apps'] if x['bundle']=='com.baidu.netdisk')['stages']['prevent']['writer']
        self.assertEqual(w['status'],'insufficientEvidence');self.assertEqual(w['reason'],'identityUnverifiedOrTruncated')
    def test_malformed_truncation_metadata_cannot_report_observed_writer(self):
        data=make_report('com.baidu.netdisk','prevent',30,30,0)
        observation=data['apps'][0]['imageDiskCache']['data']['writeObservation']
        observation['droppedEpochs']=-1
        p=self.write('negative-dropped-epochs',data)
        w=next(x for x in phase.analyze_phase_reports([('prevent',p)],bundles=BUNDLES)['apps'] if x['bundle']=='com.baidu.netdisk')['stages']['prevent']['writer']
        self.assertEqual(w['status'],'insufficientEvidence')
        self.assertEqual(w['reason'],'writerObservationMetadataInvalid')
    def test_overflow_only_writer_observation_is_insufficient(self):
        data=make_report('com.baidu.netdisk','prevent',30,30,0)
        data['apps'][0]['imageDiskCache']['data']['writeObservation']['overflow']=True
        p=self.write('overflow',data)
        w=next(x for x in phase.analyze_phase_reports([('prevent',p)],bundles=BUNDLES)['apps'] if x['bundle']=='com.baidu.netdisk')['stages']['prevent']['writer']
        self.assertEqual(w['status'],'insufficientEvidence')
        self.assertEqual(w['reason'],'identityUnverifiedOrTruncated')
    def test_malformed_epoch_overflow_and_nonempty_subtotals_are_insufficient(self):
        for mutation in ('missingOverflow','integerOverflow','nonemptyExceedsTotal','totalCountsDoNotReconcile'):
            with self.subTest(mutation=mutation):
                data=make_report('com.baidu.netdisk','prevent',30,30,0)
                counts=data['apps'][0]['imageDiskCache']['data']['writeObservation']['epochs'][0]['data']
                if mutation=='missingOverflow': counts.pop('overflow')
                elif mutation=='integerOverflow': counts['overflow']=1
                elif mutation=='nonemptyExceedsTotal': counts['attempts']=29
                else: counts['allowed']=1
                p=self.write(mutation,data)
                w=next(x for x in phase.analyze_phase_reports([('prevent',p)],bundles=BUNDLES)['apps'] if x['bundle']=='com.baidu.netdisk')['stages']['prevent']['writer']
                self.assertEqual(w['status'],'insufficientEvidence')
                self.assertIn(w['reason'],('writerCountsInvalid','writerCountsDoNotReconcile'))
    def test_epoch_enabled_requires_a_boolean_before_writer_observation(self):
        for stage in ('prevent','disabled'):
            for enabled in (None,0,1,'true'):
                with self.subTest(stage=stage,enabled=enabled):
                    data=make_report('com.baidu.netdisk','prevent',1,1,0)
                    epoch=data['apps'][0]['imageDiskCache']['data']['writeObservation']['epochs'][0]
                    if enabled is None: epoch.pop('enabled')
                    else: epoch['enabled']=enabled
                    p=self.write('enabled',data)
                    row=next(x for x in phase.analyze_phase_reports([(stage,p)],bundles=BUNDLES)['apps'] if x['bundle']=='com.baidu.netdisk')['stages'][stage]
                    self.assertEqual(row['writer']['status'],'insufficientEvidence')
                    self.assertEqual(row['writer']['reason'],'writerEpochMetadataInvalid')
                    self.assertEqual(row['outcome'],'insufficientEvidence')
    def test_epoch_identity_must_correspond_to_enabled(self):
        for stage in ('normal','disabled'):
            for enabled,identity in ((False,'verified'),(True,'notRevalidated')):
                with self.subTest(stage=stage,enabled=enabled):
                    data=make_report('com.baidu.netdisk','clean',1,0,1,enabled,identity)
                    p=self.write('identity',data)
                    row=next(x for x in phase.analyze_phase_reports([(stage,p)],bundles=BUNDLES)['apps'] if x['bundle']=='com.baidu.netdisk')['stages'][stage]
                    self.assertEqual(row['writer']['status'],'insufficientEvidence')
                    self.assertEqual(row['outcome'],'insufficientEvidence')
    def test_clean_or_disabled_epoch_cannot_contain_blocked_writes(self):
        for enabled,mode,stage in ((True,'clean','clean'),(False,'clean','disabled'),(False,'prevent','normal')):
            for writer in ('data','extended'):
                with self.subTest(enabled=enabled,mode=mode,stage=stage,writer=writer):
                    data=make_report('com.baidu.netdisk',mode,1,0,1,enabled,'verified' if enabled else 'notRevalidated',reason='appDisabled' if not enabled else 'none')
                    epoch=data['apps'][0]['imageDiskCache']['data']['writeObservation']['epochs'][0]
                    epoch['extended']=dict(attempts=0,blocked=0,allowed=0,nonemptyAttempts=0,nonemptyBlocked=0,nonemptyAllowed=0,overflow=False)
                    epoch[writer].update(attempts=2,blocked=1,allowed=1)
                    p=self.write('blocked',data)
                    row=next(x for x in phase.analyze_phase_reports([(stage,p)],bundles=BUNDLES)['apps'] if x['bundle']=='com.baidu.netdisk')['stages'][stage]
                    self.assertEqual(row['writer']['status'],'insufficientEvidence')
                    self.assertEqual(row['writer']['reason'],'writerModeCountsInvalid')
                    self.assertEqual(row['outcome'],'insufficientEvidence')
    def test_valid_writer_signals_keep_their_existing_scope(self):
        for stage,mode,enabled,attempts,blocked,allowed,expected in (
                ('prevent','prevent',True,30,29,1,'observed'),
                ('clean','clean',True,31,0,31,'observed'),
                ('disabled','clean',False,1,0,1,'notTriggered')):
            with self.subTest(stage=stage):
                data=make_report('com.baidu.netdisk',mode,attempts,blocked,allowed,enabled,'verified' if enabled else 'notRevalidated',reason='appDisabled' if not enabled else 'none')
                data['apps'][0]['imageDiskCache']['data']['writeObservation']['epochs'][0]['extended']=dict(attempts=0,blocked=0,allowed=0,nonemptyAttempts=0,nonemptyBlocked=0,nonemptyAllowed=0,overflow=False)
                p=self.write(stage,data)
                result=phase.analyze_phase_reports([(stage,p)],bundles=BUNDLES)
                row=next(x for x in result['apps'] if x['bundle']=='com.baidu.netdisk')['stages'][stage]
                self.assertEqual(row['writer']['status'],expected)
                if enabled: self.assertEqual(row['writer']['nonempty'],dict(attempts=attempts,blocked=blocked,allowed=allowed))
                self.assertEqual(row['outcome'],'insufficientEvidence')
                self.assertEqual(row['writerOutcomes']['data'],('failed' if blocked or allowed else 'insufficientEvidence') if stage=='prevent' else ('passed' if enabled else 'insufficientEvidence'))
                self.assertEqual(row['writerOutcomes']['extended'],'insufficientEvidence' if stage=='prevent' else 'notTriggered' if stage=='clean' else 'insufficientEvidence')
                self.assertEqual(result['effectVerification'],'notPerformed')
if __name__=='__main__':unittest.main()
