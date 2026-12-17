'use strict';
const assert=require('node:assert/strict'),T=require('../web/jfem_timing.js');
const p={solution:'106',case_label:'Gust',case_id:7,run_index:2,run_count:3,stage_state:'started',
 stage_category:'numerical',description:'Solving for displacements.',next_step:'Recover element forces.'};
assert.match(T.progressText(p),/Run 2 of 3.*Case 7.*Gust.*SOL106.*Solving for displacements.*Recover element forces/);
assert.match(T.progressText({...p,phase:'cutback',target_percent:20,accepted_percent:15}),/smaller step at 20.00%.*accepted load 15.00%/);
assert.match(T.progressText({...p,solution:'103',modal:{phase:'extraction',operator_applications:48}}),/48 matrix operations.*checked separately/);
assert.match(T.progressText({...p,solution:'103',modal:{phase:'extraction',requested:8,converged:3}}),/3 candidates converged of 8/);
assert.match(T.progressText({...p,failed_stage:'Factorization',check_hint:'Check disconnected parts.'},'failed'),/Factorization.*disconnected/);
assert.doesNotMatch(T.progressText(p,'cancelled'),/Solving for displacements/);
assert.match(T.progressText(p,'partial'),/Some analyses finished/);
const timing={available:true,solution_seconds:12.1,compilation_seconds:300,preparation_seconds:4,export_seconds:8,startup_overhead_seconds:36,total_seconds:360.1};
const messages=T.completion({seconds:360.1,timings:timing});
assert.match(messages[0],/12\.1 s \(compilation excluded\)/);
assert(!messages[0].includes('360.1'));
assert.match(messages[1],/compilation within measured phases 300\.0 s/);
assert.match(messages[1],/deck preparation 4\.0 s/);
assert.match(messages[1],/result export 8\.0 s/);
assert.match(messages[1],/total elapsed 360\.1 s/);
assert.match(T.completion({timings:{...timing,solution_seconds:.024117}})[0],/0\.0241 s/);
assert.match(T.completion({timings:{...timing,preparation_seconds:null,adjoint_seconds:2}})[1],/deck preparation unavailable.*optional adjoint stage 2\.0 s/);
for(const timings of [undefined,{available:false}, {...timing,solution_seconds:null}]){
 const lines=T.completion({seconds:360.1,timings});
 assert.match(lines[0],/solution time is unavailable/);
 assert(!lines[0].includes('solution completed in'));
}
const measured=(wall,compilation)=>({wall_seconds:wall,compilation_seconds:compilation,recompilation_seconds:.1,execution_seconds:wall-compilation,gc_seconds:.05});
const stages=[{phase:'analysis',label:'Analysis',category:'numerical',calls:1,depth:0,inclusive:measured(20,5),exclusive:measured(2,1)},
 {phase:'assembly',label:'Assemble elastic stiffness',category:'numerical',parent:'analysis',depth:1,calls:2,case_id:3,solution:'105',inclusive:measured(18,4),exclusive:measured(18,4)}];
const entries=T.entries({state:'done',seconds:360.1,timings:{...timing,stages}});
assert(entries.some(row=>row.kind==='numerical'&&/exclusive numerical execution 14\.0 s/.test(row.text)));
assert(entries.some(row=>row.kind==='compilation'&&/exclusive Julia compilation 4\.0 s/.test(row.text)));
assert(entries.some(row=>/case 3 SOL105.*Assemble elastic stiffness/.test(row.text)));
assert(entries.some(row=>/do not add them/.test(row.text)));
assert(!T.completion({state:'failed',timings:timing})[0].includes('solution completed'));
const sensitivity=T.entries({state:'done',progress:{worker_timings:{native_package_load:{seconds:4,compile_seconds:1,gc_seconds:.05}}}},{label:'Sensitivity'});
assert(sensitivity.some(row=>/native package load: wall 4\.0 s.*compilation 1\.0 s.*execution excluding compilation 3\.0 s/.test(row.text)));
assert(sensitivity.some(row=>/not an additive total/.test(row.text)));
const unseparated=T.entries({result:{timings_seconds:{adjoint_setup_and_solve:12,property_operators:4}}},{label:'Sensitivity'});
assert(unseparated.some(row=>row.kind==='preparation'&&/adjoint setup and solve: 12\.0 s wall, including any compilation/.test(row.text)));
assert(!unseparated.some(row=>row.kind==='numerical'));
const warm=T.entries({state:'done',seconds:4,result:{worker_timings:{sensitivity_compute:{...measured(3,1),seconds:3}}}},{label:'Sensitivity'});
assert.match(warm[0].text,/Sensitivity calculation completed: execution excluding measured compilation 2\.0 s; measured Julia compilation 1\.0 s/);
assert.match(warm[1].text,/not a pure solution-time measurement.*total request elapsed 4\.0 s/);
assert(!warm[0].text.includes('solution completed'));
const incomplete=T.completion({state:'failed',progress:{worker_timings:{sensitivity_compute:measured(2,3)}}});
assert.match(incomplete[0],/calculation failed.*execution excluding measured compilation unavailable/);
assert.match(incomplete[1],/overlap across Julia threads/);
const parallelStage={phase:'assembly',category:'numerical',inclusive:{wall_seconds:32.7,compilation_seconds:634.2},
 exclusive:{wall_seconds:32.7,compilation_seconds:634.2,execution_seconds:null}};
assert(T.stageEntries([parallelStage],'JFEM').some(row=>/aggregate compiler work across threads 634\.2 s.*cannot be separated/.test(row.text)));
assert.match(T.completion({seconds:40,timings:{available:false,stages:[parallelStage]}})[1],/Aggregate compiler work across threads.*cannot be separated/);
console.log('JFEM timing messages: solve time and preparation separated; unavailable timing stays explicit.');
