#include "orb_kernel.h"
#define LEAN_EXPORT
#define lean_uint8_dec_eq(a, b) ((uint8_t)((a) == (b)))
#define lean_uint8_dec_lt(a, b) ((uint8_t)((a) < (b)))
#define lean_uint8_dec_le(a, b) ((uint8_t)((a) <= (b)))
#define lean_uint8_add(a, b) ((uint8_t)((a) + (b)))
#define lean_uint8_to_uint32(a) ((uint32_t)(a))
#define lean_uint8_to_uint64(a) ((uint64_t)(a))
#define lean_uint32_dec_eq(a, b) ((uint8_t)((a) == (b)))
#define lean_uint32_dec_lt(a, b) ((uint8_t)((a) < (b)))
#define lean_uint32_dec_le(a, b) ((uint8_t)((a) <= (b)))
#define lean_uint32_add(a, b) ((uint32_t)((a) + (b)))
#define lean_uint32_sub(a, b) ((uint32_t)((a) - (b)))
#define lean_uint32_mul(a, b) ((uint32_t)((a) * (b)))
#define lean_uint32_lor(a, b) ((uint32_t)((a) | (b)))
#define lean_uint32_land(a, b) ((uint32_t)((a) & (b)))
#define lean_uint32_xor(a, b) ((uint32_t)((a) ^ (b)))
#define lean_uint32_shift_left(a, b) ((uint32_t)((a) << (b)))
#define lean_uint32_shift_right(a, b) ((uint32_t)((a) >> (b)))
#define lean_uint32_to_uint64(a) ((uint64_t)(a))
#define lean_uint64_dec_eq(a, b) ((uint8_t)((a) == (b)))
#define lean_uint64_dec_lt(a, b) ((uint8_t)((a) < (b)))
#define lean_uint64_dec_le(a, b) ((uint8_t)((a) <= (b)))
#define lean_uint64_add(a, b) ((uint64_t)((a) + (b)))
#define lean_uint64_sub(a, b) ((uint64_t)((a) - (b)))
#define lean_uint64_mul(a, b) ((uint64_t)((a) * (b)))
#define lean_uint64_div(a, b) ((uint64_t)((a) / (b)))
#define lean_uint64_mod(a, b) ((uint64_t)((a) % (b)))
#define lean_uint64_lor(a, b) ((uint64_t)((a) | (b)))
#define lean_uint64_land(a, b) ((uint64_t)((a) & (b)))
#define lean_uint64_xor(a, b) ((uint64_t)((a) ^ (b)))
#define lean_uint64_shift_left(a, b) ((uint64_t)((a) << (b)))
#define lean_uint64_shift_right(a, b) ((uint64_t)((a) >> (b)))
#define lean_uint64_to_uint32(a) ((uint32_t)(a))
LEAN_EXPORT uint8_t orb_verify_writer_reuse(uint8_t v_hasContinue_1_, uint8_t v_contTrackNonempty_2_, uint8_t v_contMatchesStored_3_, uint8_t v_hasAnyEdit_4_, uint8_t v_workChanged_5_, uint8_t v_identityUpdated_6_){
_start:
{
uint8_t v___x_7_; uint8_t v___x_8_;
v___x_7_ = 1;
v___x_8_ = lean_uint8_dec_eq(v_hasContinue_1_, v___x_7_);
if (v___x_8_ == 0)
{
uint8_t v___x_9_; uint8_t v___x_10_;
v___x_9_ = 0;
v___x_10_ = lean_uint8_dec_eq(v_workChanged_5_, v___x_9_);
if (v___x_10_ == 0)
{
uint8_t v___x_11_;
v___x_11_ = lean_uint8_dec_eq(v_identityUpdated_6_, v___x_7_);
if (v___x_11_ == 0)
{
return v___x_9_;
}
else
{
return v___x_7_;
}
}
else
{
return v___x_7_;
}
}
else
{
uint8_t v___x_12_;
v___x_12_ = lean_uint8_dec_eq(v_contTrackNonempty_2_, v___x_7_);
if (v___x_12_ == 0)
{
uint8_t v___x_13_;
v___x_13_ = 0;
return v___x_13_;
}
else
{
uint8_t v___x_14_;
v___x_14_ = lean_uint8_dec_eq(v_contMatchesStored_3_, v___x_7_);
if (v___x_14_ == 0)
{
uint8_t v___x_15_;
v___x_15_ = 0;
return v___x_15_;
}
else
{
uint8_t v___x_16_; uint8_t v___x_17_;
v___x_16_ = 0;
v___x_17_ = lean_uint8_dec_eq(v_hasAnyEdit_4_, v___x_16_);
if (v___x_17_ == 0)
{
return v___x_16_;
}
else
{
return v___x_7_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_verify_lease_mode(uint8_t v_writerFlag_32_, uint8_t v_hasReadonlyTag_33_, uint8_t v_hasWriterTag_34_, uint8_t v_isReadonlyIntent_35_){
_start:
{
uint8_t v___x_36_; uint8_t v___x_37_;
v___x_36_ = 0;
v___x_37_ = lean_uint8_dec_eq(v_writerFlag_32_, v___x_36_);
if (v___x_37_ == 0)
{
uint8_t v___x_38_; uint8_t v___x_39_;
v___x_38_ = 1;
v___x_39_ = lean_uint8_dec_eq(v_hasReadonlyTag_33_, v___x_38_);
if (v___x_39_ == 0)
{
uint8_t v___x_40_;
v___x_40_ = lean_uint8_dec_eq(v_writerFlag_32_, v___x_38_);
if (v___x_40_ == 0)
{
uint8_t v___x_41_;
v___x_41_ = lean_uint8_dec_eq(v_hasWriterTag_34_, v___x_38_);
if (v___x_41_ == 0)
{
uint8_t v___x_42_;
v___x_42_ = lean_uint8_dec_eq(v_isReadonlyIntent_35_, v___x_38_);
if (v___x_42_ == 0)
{
return v___x_38_;
}
else
{
return v___x_36_;
}
}
else
{
return v___x_38_;
}
}
else
{
return v___x_38_;
}
}
else
{
return v___x_36_;
}
}
else
{
return v___x_36_;
}
}
}

LEAN_EXPORT uint8_t orb_verify_track_hold(uint8_t v_inUnresolved_53_, uint8_t v_inQueued_54_, uint8_t v_hasLiveOwner_55_, uint8_t v_nativeGoalHolds_56_){
_start:
{
uint8_t v___x_57_; uint8_t v___x_58_;
v___x_57_ = 1;
v___x_58_ = lean_uint8_dec_eq(v_inUnresolved_53_, v___x_57_);
if (v___x_58_ == 0)
{
uint8_t v___x_59_;
v___x_59_ = lean_uint8_dec_eq(v_inQueued_54_, v___x_57_);
if (v___x_59_ == 0)
{
uint8_t v___x_60_;
v___x_60_ = lean_uint8_dec_eq(v_hasLiveOwner_55_, v___x_57_);
if (v___x_60_ == 0)
{
uint8_t v___x_61_;
v___x_61_ = lean_uint8_dec_eq(v_nativeGoalHolds_56_, v___x_57_);
if (v___x_61_ == 0)
{
uint8_t v___x_62_;
v___x_62_ = 0;
return v___x_62_;
}
else
{
return v___x_57_;
}
}
else
{
return v___x_57_;
}
}
else
{
return v___x_57_;
}
}
else
{
return v___x_57_;
}
}
}

LEAN_EXPORT uint8_t orb_verify_repo_disjoint(uint8_t v_handleRepoKnown_73_, uint8_t v_targetRepoKnown_74_, uint8_t v_sameRepo_75_){
_start:
{
uint8_t v___x_76_; uint8_t v___x_77_;
v___x_76_ = 1;
v___x_77_ = lean_uint8_dec_eq(v_handleRepoKnown_73_, v___x_76_);
if (v___x_77_ == 0)
{
uint8_t v___x_78_;
v___x_78_ = 0;
return v___x_78_;
}
else
{
uint8_t v___x_79_;
v___x_79_ = lean_uint8_dec_eq(v_targetRepoKnown_74_, v___x_76_);
if (v___x_79_ == 0)
{
uint8_t v___x_80_;
v___x_80_ = 0;
return v___x_80_;
}
else
{
uint8_t v___x_81_; uint8_t v___x_82_;
v___x_81_ = 0;
v___x_82_ = lean_uint8_dec_eq(v_sameRepo_75_, v___x_81_);
if (v___x_82_ == 0)
{
return v___x_81_;
}
else
{
return v___x_76_;
}
}
}
}
}

LEAN_EXPORT uint8_t orb_verify_remote_outbox(uint8_t v_opKind_91_, uint8_t v_alreadyExists_92_, uint8_t v_sameMission_93_, uint8_t v_isCancelled_94_, uint8_t v_isSuperseded_95_, uint8_t v_sessionReady_96_, uint8_t v_prUnsupported_97_, uint8_t v_hasJobId_98_, uint8_t v_deliveryAbandonable_99_){
_start:
{
uint8_t v___x_100_; uint8_t v___x_113_;
v___x_100_ = 0;
v___x_113_ = lean_uint8_dec_eq(v_opKind_91_, v___x_100_);
if (v___x_113_ == 0)
{
goto v___jp_101_;
}
else
{
uint8_t v___x_114_; uint8_t v___x_115_;
v___x_114_ = 1;
v___x_115_ = lean_uint8_dec_eq(v_alreadyExists_92_, v___x_114_);
if (v___x_115_ == 0)
{
goto v___jp_107_;
}
else
{
uint8_t v___x_116_;
v___x_116_ = lean_uint8_dec_eq(v_sameMission_93_, v___x_114_);
if (v___x_116_ == 0)
{
goto v___jp_107_;
}
else
{
uint8_t v___x_117_;
v___x_117_ = lean_uint8_dec_eq(v_isCancelled_94_, v___x_100_);
if (v___x_117_ == 0)
{
goto v___jp_107_;
}
else
{
return v___x_114_;
}
}
}
}
v___jp_101_:
{
uint8_t v___x_102_;
v___x_102_ = lean_uint8_dec_eq(v_opKind_91_, v___x_100_);
if (v___x_102_ == 0)
{
uint8_t v___x_103_;
v___x_103_ = lean_uint8_dec_eq(v_hasJobId_98_, v___x_100_);
if (v___x_103_ == 0)
{
uint8_t v___x_104_; uint8_t v___x_105_;
v___x_104_ = 1;
v___x_105_ = lean_uint8_dec_eq(v_deliveryAbandonable_99_, v___x_104_);
if (v___x_105_ == 0)
{
return v___x_100_;
}
else
{
return v___x_104_;
}
}
else
{
uint8_t v___x_106_;
v___x_106_ = 1;
return v___x_106_;
}
}
else
{
return v___x_100_;
}
}
v___jp_107_:
{
uint8_t v___x_108_;
v___x_108_ = lean_uint8_dec_eq(v_alreadyExists_92_, v___x_100_);
if (v___x_108_ == 0)
{
goto v___jp_101_;
}
else
{
uint8_t v___x_109_;
v___x_109_ = lean_uint8_dec_eq(v_isSuperseded_95_, v___x_100_);
if (v___x_109_ == 0)
{
goto v___jp_101_;
}
else
{
uint8_t v___x_110_; uint8_t v___x_111_;
v___x_110_ = 1;
v___x_111_ = lean_uint8_dec_eq(v_sessionReady_96_, v___x_110_);
if (v___x_111_ == 0)
{
goto v___jp_101_;
}
else
{
uint8_t v___x_112_;
v___x_112_ = lean_uint8_dec_eq(v_prUnsupported_97_, v___x_100_);
if (v___x_112_ == 0)
{
goto v___jp_101_;
}
else
{
return v___x_110_;
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_verify_job_transition(uint8_t v_fromState_138_, uint8_t v_toState_139_){
_start:
{
uint8_t v___x_140_; uint8_t v___x_154_;
v___x_140_ = 0;
v___x_154_ = lean_uint8_dec_eq(v_fromState_138_, v___x_140_);
if (v___x_154_ == 0)
{
goto v___jp_147_;
}
else
{
uint8_t v___x_155_; uint8_t v___x_156_;
v___x_155_ = 1;
v___x_156_ = lean_uint8_dec_le(v___x_155_, v_toState_139_);
if (v___x_156_ == 0)
{
goto v___jp_147_;
}
else
{
uint8_t v___x_157_; uint8_t v___x_158_;
v___x_157_ = 5;
v___x_158_ = lean_uint8_dec_le(v_toState_139_, v___x_157_);
if (v___x_158_ == 0)
{
goto v___jp_147_;
}
else
{
return v___x_155_;
}
}
}
v___jp_141_:
{
uint8_t v___x_142_; uint8_t v___x_143_;
v___x_142_ = 5;
v___x_143_ = lean_uint8_dec_eq(v_fromState_138_, v___x_142_);
if (v___x_143_ == 0)
{
return v___x_140_;
}
else
{
uint8_t v___x_144_; uint8_t v___x_145_;
v___x_144_ = 4;
v___x_145_ = lean_uint8_dec_eq(v_toState_139_, v___x_144_);
if (v___x_145_ == 0)
{
return v___x_140_;
}
else
{
uint8_t v___x_146_;
v___x_146_ = 1;
return v___x_146_;
}
}
}
v___jp_147_:
{
uint8_t v___x_148_; uint8_t v___x_149_;
v___x_148_ = 1;
v___x_149_ = lean_uint8_dec_eq(v_fromState_138_, v___x_148_);
if (v___x_149_ == 0)
{
goto v___jp_141_;
}
else
{
uint8_t v___x_150_; uint8_t v___x_151_;
v___x_150_ = 2;
v___x_151_ = lean_uint8_dec_le(v___x_150_, v_toState_139_);
if (v___x_151_ == 0)
{
goto v___jp_141_;
}
else
{
uint8_t v___x_152_; uint8_t v___x_153_;
v___x_152_ = 5;
v___x_153_ = lean_uint8_dec_le(v_toState_139_, v___x_152_);
if (v___x_153_ == 0)
{
goto v___jp_141_;
}
else
{
return v___x_148_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_verify_bundle_budget(uint8_t v_isComplete_165_, uint64_t v_decodedBytes_166_, uint64_t v_overlayCap_167_, uint64_t v_completeCap_168_, uint64_t v_maxBytes_169_){
_start:
{
uint8_t v___x_170_; uint64_t v___y_172_; uint8_t v___x_177_;
v___x_170_ = 1;
v___x_177_ = lean_uint8_dec_eq(v_isComplete_165_, v___x_170_);
if (v___x_177_ == 0)
{
v___y_172_ = v_overlayCap_167_;
goto v___jp_171_;
}
else
{
v___y_172_ = v_completeCap_168_;
goto v___jp_171_;
}
v___jp_171_:
{
uint8_t v___x_173_;
v___x_173_ = lean_uint64_dec_le(v_decodedBytes_166_, v___y_172_);
if (v___x_173_ == 0)
{
uint8_t v___x_174_;
v___x_174_ = 0;
return v___x_174_;
}
else
{
uint8_t v___x_175_;
v___x_175_ = lean_uint64_dec_le(v_decodedBytes_166_, v_maxBytes_169_);
if (v___x_175_ == 0)
{
uint8_t v___x_176_;
v___x_176_ = 0;
return v___x_176_;
}
else
{
return v___x_170_;
}
}
}
}
}

LEAN_EXPORT uint8_t orb_verify_token_rotation(uint8_t v_presentedNonEmpty_190_, uint8_t v_matchCurrent_191_, uint8_t v_prevNonEmpty_192_, uint8_t v_matchPrev_193_, uint8_t v_scopeAndExpiryOk_194_){
_start:
{
uint8_t v___x_195_; uint8_t v___x_199_;
v___x_195_ = 1;
v___x_199_ = lean_uint8_dec_eq(v_presentedNonEmpty_190_, v___x_195_);
if (v___x_199_ == 0)
{
uint8_t v___x_200_;
v___x_200_ = 0;
return v___x_200_;
}
else
{
uint8_t v___x_201_;
v___x_201_ = lean_uint8_dec_eq(v_matchCurrent_191_, v___x_195_);
if (v___x_201_ == 0)
{
uint8_t v___x_202_;
v___x_202_ = lean_uint8_dec_eq(v_prevNonEmpty_192_, v___x_195_);
if (v___x_202_ == 0)
{
uint8_t v___x_203_;
v___x_203_ = 0;
return v___x_203_;
}
else
{
uint8_t v___x_204_;
v___x_204_ = lean_uint8_dec_eq(v_matchPrev_193_, v___x_195_);
if (v___x_204_ == 0)
{
uint8_t v___x_205_;
v___x_205_ = 0;
return v___x_205_;
}
else
{
goto v___jp_196_;
}
}
}
else
{
goto v___jp_196_;
}
}
v___jp_196_:
{
uint8_t v___x_197_;
v___x_197_ = lean_uint8_dec_eq(v_scopeAndExpiryOk_194_, v___x_195_);
if (v___x_197_ == 0)
{
uint8_t v___x_198_;
v___x_198_ = 0;
return v___x_198_;
}
else
{
return v___x_195_;
}
}
}
}

LEAN_EXPORT uint8_t orb_verify_log_window(uint64_t v_offset_218_, uint64_t v_reqLen_219_, uint64_t v_maxChunk_220_, uint64_t v_hardCap_221_, uint64_t v_fileSize_222_, uint64_t v_actualLen_223_){
_start:
{
uint8_t v___x_224_;
v___x_224_ = lean_uint64_dec_le(v_offset_218_, v_fileSize_222_);
if (v___x_224_ == 0)
{
uint8_t v___x_225_;
v___x_225_ = 0;
return v___x_225_;
}
else
{
uint8_t v___x_226_;
v___x_226_ = lean_uint64_dec_le(v_reqLen_219_, v_maxChunk_220_);
if (v___x_226_ == 0)
{
uint8_t v___x_227_;
v___x_227_ = 0;
return v___x_227_;
}
else
{
uint8_t v___x_228_;
v___x_228_ = lean_uint64_dec_le(v_maxChunk_220_, v_hardCap_221_);
if (v___x_228_ == 0)
{
uint8_t v___x_229_;
v___x_229_ = 0;
return v___x_229_;
}
else
{
uint8_t v___x_230_;
v___x_230_ = lean_uint64_dec_le(v_actualLen_223_, v_reqLen_219_);
if (v___x_230_ == 0)
{
uint8_t v___x_231_;
v___x_231_ = 0;
return v___x_231_;
}
else
{
uint64_t v___x_232_; uint8_t v___x_233_;
v___x_232_ = lean_uint64_sub(v_fileSize_222_, v_offset_218_);
v___x_233_ = lean_uint64_dec_le(v_actualLen_223_, v___x_232_);
if (v___x_233_ == 0)
{
uint8_t v___x_234_;
v___x_234_ = 0;
return v___x_234_;
}
else
{
uint8_t v___x_235_;
v___x_235_ = 1;
return v___x_235_;
}
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_mix64_word(uint64_t v_acc_250_, uint64_t v_word_251_){
_start:
{
uint64_t v___x_252_; uint64_t v___x_253_; uint64_t v_v1_254_; uint64_t v___x_255_; uint64_t v___x_256_; uint64_t v___x_257_; uint64_t v___x_258_; uint64_t v_v2_259_; uint64_t v___x_260_; uint64_t v_v3_261_; uint64_t v___x_262_; uint64_t v___x_263_; uint64_t v___x_264_;
v___x_252_ = 13787848793156543929ULL;
v___x_253_ = lean_uint64_mul(v_word_251_, v___x_252_);
v_v1_254_ = lean_uint64_add(v_acc_250_, v___x_253_);
v___x_255_ = 31ULL;
v___x_256_ = lean_uint64_shift_left(v_v1_254_, v___x_255_);
v___x_257_ = 33ULL;
v___x_258_ = lean_uint64_shift_right(v_v1_254_, v___x_257_);
v_v2_259_ = lean_uint64_lor(v___x_256_, v___x_258_);
v___x_260_ = 11400714819323198485ULL;
v_v3_261_ = lean_uint64_mul(v_v2_259_, v___x_260_);
v___x_262_ = 27ULL;
v___x_263_ = lean_uint64_shift_right(v_v3_261_, v___x_262_);
v___x_264_ = lean_uint64_xor(v_v3_261_, v___x_263_);
return v___x_264_;
}
}

LEAN_EXPORT uint32_t orb_proxy_step(uint8_t v_committed_271_, uint8_t v_chunkCommits_272_, uint8_t v_stalled_273_, uint32_t v_retries_274_, uint32_t v_maxRetries_275_){
_start:
{
uint32_t v___y_277_; uint8_t v___x_280_; uint32_t v___y_282_; uint8_t v___x_297_;
v___x_280_ = 1;
v___x_297_ = lean_uint8_dec_eq(v_committed_271_, v___x_280_);
if (v___x_297_ == 0)
{
uint8_t v___x_298_;
v___x_298_ = lean_uint8_dec_eq(v_chunkCommits_272_, v___x_280_);
if (v___x_298_ == 0)
{
uint32_t v___x_299_;
v___x_299_ = 0;
v___y_282_ = v___x_299_;
goto v___jp_281_;
}
else
{
goto v___jp_295_;
}
}
else
{
goto v___jp_295_;
}
v___jp_276_:
{
uint32_t v___x_278_; uint32_t v___x_279_;
v___x_278_ = 768;
v___x_279_ = lean_uint32_lor(v___y_277_, v___x_278_);
return v___x_279_;
}
v___jp_281_:
{
uint8_t v___x_283_;
v___x_283_ = lean_uint8_dec_eq(v_stalled_273_, v___x_280_);
if (v___x_283_ == 0)
{
return v___y_282_;
}
else
{
uint8_t v___x_284_; uint8_t v___x_285_;
v___x_284_ = 0;
v___x_285_ = lean_uint8_dec_eq(v_committed_271_, v___x_284_);
if (v___x_285_ == 0)
{
v___y_277_ = v___y_282_;
goto v___jp_276_;
}
else
{
uint8_t v___x_286_;
v___x_286_ = lean_uint32_dec_lt(v_retries_274_, v_maxRetries_275_);
if (v___x_286_ == 0)
{
v___y_277_ = v___y_282_;
goto v___jp_276_;
}
else
{
uint32_t v___x_287_; uint32_t v___x_288_; uint32_t v___x_289_; uint8_t v___x_290_;
v___x_287_ = 2;
v___x_288_ = 1;
v___x_289_ = lean_uint32_add(v_retries_274_, v___x_288_);
v___x_290_ = lean_uint32_dec_le(v___x_287_, v___x_289_);
if (v___x_290_ == 0)
{
uint32_t v___x_291_; uint32_t v___x_292_;
v___x_291_ = 256;
v___x_292_ = lean_uint32_lor(v___y_282_, v___x_291_);
return v___x_292_;
}
else
{
uint32_t v___x_293_; uint32_t v___x_294_;
v___x_293_ = 66048;
v___x_294_ = lean_uint32_lor(v___y_282_, v___x_293_);
return v___x_294_;
}
}
}
}
}
v___jp_295_:
{
uint32_t v___x_296_;
v___x_296_ = 1;
v___y_282_ = v___x_296_;
goto v___jp_281_;
}
}
}

LEAN_EXPORT uint32_t orb_stream_deadlines(uint64_t v_clientElapsedMs_312_, uint64_t v_keepaliveMs_313_, uint64_t v_upstreamElapsedMs_314_, uint64_t v_baseIdleMs_315_, uint64_t v_providerFloorMs_316_, uint8_t v_atEventBoundary_317_, uint8_t v_hasMissionHeader_318_, uint8_t v_authVerified_319_){
_start:
{
uint32_t v___y_321_; uint32_t v___y_322_; uint32_t v___y_323_; uint32_t v___y_327_; uint32_t v___y_328_; uint32_t v___y_331_; uint32_t v___y_332_; uint64_t v___y_338_; uint32_t v___y_339_; uint64_t v___y_344_; uint64_t v___y_347_; uint8_t v___x_352_;
v___x_352_ = lean_uint64_dec_lt(v_baseIdleMs_315_, v_providerFloorMs_316_);
if (v___x_352_ == 0)
{
v___y_347_ = v_baseIdleMs_315_;
goto v___jp_346_;
}
else
{
v___y_347_ = v_providerFloorMs_316_;
goto v___jp_346_;
}
v___jp_320_:
{
uint32_t v___x_324_; uint32_t v___x_325_;
v___x_324_ = lean_uint32_lor(v___y_321_, v___y_322_);
v___x_325_ = lean_uint32_lor(v___x_324_, v___y_323_);
return v___x_325_;
}
v___jp_326_:
{
uint32_t v___x_329_;
v___x_329_ = 0;
v___y_321_ = v___y_327_;
v___y_322_ = v___y_328_;
v___y_323_ = v___x_329_;
goto v___jp_320_;
}
v___jp_330_:
{
uint8_t v___x_333_; uint8_t v___x_334_;
v___x_333_ = 1;
v___x_334_ = lean_uint8_dec_eq(v_hasMissionHeader_318_, v___x_333_);
if (v___x_334_ == 0)
{
v___y_327_ = v___y_331_;
v___y_328_ = v___y_332_;
goto v___jp_326_;
}
else
{
uint8_t v___x_335_;
v___x_335_ = lean_uint8_dec_eq(v_authVerified_319_, v___x_333_);
if (v___x_335_ == 0)
{
v___y_327_ = v___y_331_;
v___y_328_ = v___y_332_;
goto v___jp_326_;
}
else
{
uint32_t v___x_336_;
v___x_336_ = 65536;
v___y_321_ = v___y_331_;
v___y_322_ = v___y_332_;
v___y_323_ = v___x_336_;
goto v___jp_320_;
}
}
}
v___jp_337_:
{
uint8_t v___x_340_;
v___x_340_ = lean_uint64_dec_le(v___y_338_, v_upstreamElapsedMs_314_);
if (v___x_340_ == 0)
{
uint32_t v___x_341_;
v___x_341_ = 0;
v___y_331_ = v___y_339_;
v___y_332_ = v___x_341_;
goto v___jp_330_;
}
else
{
uint32_t v___x_342_;
v___x_342_ = 256;
v___y_331_ = v___y_339_;
v___y_332_ = v___x_342_;
goto v___jp_330_;
}
}
v___jp_343_:
{
uint32_t v___x_345_;
v___x_345_ = 0;
v___y_338_ = v___y_344_;
v___y_339_ = v___x_345_;
goto v___jp_337_;
}
v___jp_346_:
{
uint8_t v___x_348_;
v___x_348_ = lean_uint64_dec_le(v_keepaliveMs_313_, v_clientElapsedMs_312_);
if (v___x_348_ == 0)
{
v___y_344_ = v___y_347_;
goto v___jp_343_;
}
else
{
uint8_t v___x_349_; uint8_t v___x_350_;
v___x_349_ = 1;
v___x_350_ = lean_uint8_dec_eq(v_atEventBoundary_317_, v___x_349_);
if (v___x_350_ == 0)
{
v___y_344_ = v___y_347_;
goto v___jp_343_;
}
else
{
uint32_t v___x_351_;
v___x_351_ = 1;
v___y_338_ = v___y_347_;
v___y_339_ = v___x_351_;
goto v___jp_337_;
}
}
}
}
}

LEAN_EXPORT uint32_t orb_breaker_step(uint8_t v_reason_371_, uint32_t v_transientStreak_372_, uint32_t v_transientThreshold_373_){
_start:
{
uint32_t v___y_375_; uint8_t v___x_380_; uint8_t v___x_381_;
v___x_380_ = 0;
v___x_381_ = lean_uint8_dec_eq(v_reason_371_, v___x_380_);
if (v___x_381_ == 0)
{
uint8_t v___x_382_; uint8_t v___x_383_;
v___x_382_ = 4;
v___x_383_ = lean_uint8_dec_eq(v_reason_371_, v___x_382_);
if (v___x_383_ == 0)
{
uint8_t v___x_384_; uint8_t v___x_385_;
v___x_384_ = 2;
v___x_385_ = lean_uint8_dec_eq(v_reason_371_, v___x_384_);
if (v___x_385_ == 0)
{
uint8_t v___x_389_; uint8_t v___x_390_;
v___x_389_ = 3;
v___x_390_ = lean_uint8_dec_eq(v_reason_371_, v___x_389_);
if (v___x_390_ == 0)
{
uint8_t v___x_391_; uint8_t v___x_392_;
v___x_391_ = 1;
v___x_392_ = lean_uint8_dec_eq(v_reason_371_, v___x_391_);
if (v___x_392_ == 0)
{
uint8_t v___x_393_; uint8_t v___x_394_;
v___x_393_ = 6;
v___x_394_ = lean_uint8_dec_eq(v_reason_371_, v___x_393_);
if (v___x_394_ == 0)
{
uint32_t v___x_395_;
v___x_395_ = 65536;
return v___x_395_;
}
else
{
uint32_t v___x_396_;
v___x_396_ = 1;
return v___x_396_;
}
}
else
{
uint32_t v___x_397_;
v___x_397_ = 65792;
return v___x_397_;
}
}
else
{
goto v___jp_386_;
}
}
else
{
goto v___jp_386_;
}
v___jp_386_:
{
if (v___x_385_ == 0)
{
uint32_t v___x_387_;
v___x_387_ = 0;
v___y_375_ = v___x_387_;
goto v___jp_374_;
}
else
{
uint32_t v___x_388_;
v___x_388_ = 256;
v___y_375_ = v___x_388_;
goto v___jp_374_;
}
}
}
else
{
uint8_t v___x_398_;
v___x_398_ = lean_uint32_dec_le(v_transientThreshold_373_, v_transientStreak_372_);
if (v___x_398_ == 0)
{
uint32_t v___x_399_;
v___x_399_ = 0;
return v___x_399_;
}
else
{
uint32_t v___x_400_; uint8_t v___x_401_;
v___x_400_ = 1;
v___x_401_ = lean_uint32_dec_le(v___x_400_, v_transientThreshold_373_);
if (v___x_401_ == 0)
{
uint32_t v___x_402_;
v___x_402_ = 0;
return v___x_402_;
}
else
{
uint32_t v___x_403_;
v___x_403_ = 65536;
return v___x_403_;
}
}
}
}
else
{
uint32_t v___x_404_;
v___x_404_ = 0;
return v___x_404_;
}
v___jp_374_:
{
uint32_t v___x_376_; uint32_t v___x_377_; uint32_t v___x_378_; uint32_t v___x_379_;
v___x_376_ = 1;
v___x_377_ = lean_uint32_lor(v___x_376_, v___y_375_);
v___x_378_ = 65536;
v___x_379_ = lean_uint32_lor(v___x_377_, v___x_378_);
return v___x_379_;
}
}
}

LEAN_EXPORT uint8_t orb_mission_step(uint8_t v_armed_413_, uint8_t v_signal_414_, uint8_t v_continuationPending_415_, uint8_t v_wakeupArmed_416_, uint8_t v_madeProgress_417_, uint32_t v_priorNoProgress_418_, uint32_t v_maxNoProgress_419_, uint32_t v_priorContinuations_420_, uint32_t v_maxContinuations_421_, uint32_t v_hasMaxCont_422_){
_start:
{
uint8_t v___x_423_; uint8_t v___x_424_;
v___x_423_ = 0;
v___x_424_ = lean_uint8_dec_eq(v_armed_413_, v___x_423_);
if (v___x_424_ == 0)
{
uint8_t v___x_425_; uint8_t v___x_426_;
v___x_425_ = 1;
v___x_426_ = lean_uint8_dec_eq(v_signal_414_, v___x_425_);
if (v___x_426_ == 0)
{
uint8_t v___x_427_; uint8_t v___x_428_;
v___x_427_ = 2;
v___x_428_ = lean_uint8_dec_eq(v_signal_414_, v___x_427_);
if (v___x_428_ == 0)
{
uint8_t v___x_429_;
v___x_429_ = lean_uint8_dec_eq(v_continuationPending_415_, v___x_425_);
if (v___x_429_ == 0)
{
uint8_t v___x_430_;
v___x_430_ = lean_uint8_dec_eq(v_wakeupArmed_416_, v___x_425_);
if (v___x_430_ == 0)
{
uint32_t v___x_431_; uint32_t v___y_433_; uint32_t v___y_434_; uint32_t v___y_444_; uint8_t v___x_448_;
v___x_431_ = 1;
v___x_448_ = lean_uint32_dec_le(v___x_431_, v_maxNoProgress_419_);
if (v___x_448_ == 0)
{
v___y_444_ = v___x_431_;
goto v___jp_443_;
}
else
{
v___y_444_ = v_maxNoProgress_419_;
goto v___jp_443_;
}
v___jp_432_:
{
uint8_t v___x_435_;
v___x_435_ = lean_uint32_dec_le(v___y_433_, v___y_434_);
if (v___x_435_ == 0)
{
uint8_t v___x_436_;
v___x_436_ = lean_uint32_dec_eq(v_hasMaxCont_422_, v___x_431_);
if (v___x_436_ == 0)
{
uint8_t v___x_437_;
v___x_437_ = 7;
return v___x_437_;
}
else
{
uint32_t v___x_438_; uint8_t v___x_439_;
v___x_438_ = lean_uint32_add(v_priorContinuations_420_, v___x_431_);
v___x_439_ = lean_uint32_dec_lt(v_maxContinuations_421_, v___x_438_);
if (v___x_439_ == 0)
{
uint8_t v___x_440_;
v___x_440_ = 7;
return v___x_440_;
}
else
{
uint8_t v___x_441_;
v___x_441_ = 6;
return v___x_441_;
}
}
}
else
{
uint8_t v___x_442_;
v___x_442_ = 5;
return v___x_442_;
}
}
v___jp_443_:
{
uint8_t v___x_445_;
v___x_445_ = lean_uint8_dec_eq(v_madeProgress_417_, v___x_425_);
if (v___x_445_ == 0)
{
uint32_t v___x_446_;
v___x_446_ = lean_uint32_add(v_priorNoProgress_418_, v___x_431_);
v___y_433_ = v___y_444_;
v___y_434_ = v___x_446_;
goto v___jp_432_;
}
else
{
uint32_t v___x_447_;
v___x_447_ = 0;
v___y_433_ = v___y_444_;
v___y_434_ = v___x_447_;
goto v___jp_432_;
}
}
}
else
{
uint8_t v___x_449_;
v___x_449_ = 4;
return v___x_449_;
}
}
else
{
uint8_t v___x_450_;
v___x_450_ = 3;
return v___x_450_;
}
}
else
{
return v___x_427_;
}
}
else
{
return v___x_425_;
}
}
else
{
return v___x_423_;
}
}
}

LEAN_EXPORT uint8_t orb_reconcile_step(uint8_t v_status_473_, uint8_t v_isClientPlaced_474_, uint8_t v_sameBootId_475_, uint8_t v_isAssistantMode_476_, uint8_t v_runningInActor_477_, uint8_t v_hasLiveScope_478_, uint8_t v_hasDurableRun_479_, uint8_t v_recentlyUpdated_480_, uint8_t v_hasEvents_481_, uint8_t v_alreadyOrphaned_482_, uint8_t v_isServiceRestart_483_, uint8_t v_withinHorizon_484_, uint8_t v_liveRetryExists_485_){
_start:
{
uint8_t v___x_486_; uint8_t v___x_487_;
v___x_486_ = 1;
v___x_487_ = lean_uint8_dec_eq(v_isClientPlaced_474_, v___x_486_);
if (v___x_487_ == 0)
{
uint8_t v___x_488_;
v___x_488_ = lean_uint8_dec_eq(v_sameBootId_475_, v___x_486_);
if (v___x_488_ == 0)
{
uint8_t v___x_489_;
v___x_489_ = lean_uint8_dec_eq(v_runningInActor_477_, v___x_486_);
if (v___x_489_ == 0)
{
uint8_t v___x_490_;
v___x_490_ = lean_uint8_dec_eq(v_hasLiveScope_478_, v___x_486_);
if (v___x_490_ == 0)
{
uint8_t v___x_491_;
v___x_491_ = lean_uint8_dec_eq(v_hasDurableRun_479_, v___x_486_);
if (v___x_491_ == 0)
{
uint8_t v___x_492_; uint8_t v___x_493_;
v___x_492_ = 0;
v___x_493_ = lean_uint8_dec_eq(v_status_473_, v___x_492_);
if (v___x_493_ == 0)
{
uint8_t v___x_494_;
v___x_494_ = lean_uint8_dec_eq(v_status_473_, v___x_486_);
if (v___x_494_ == 0)
{
uint8_t v___x_495_; uint8_t v___x_496_;
v___x_495_ = 2;
v___x_496_ = lean_uint8_dec_eq(v_status_473_, v___x_495_);
if (v___x_496_ == 0)
{
return v___x_492_;
}
else
{
uint8_t v___x_497_;
v___x_497_ = lean_uint8_dec_eq(v_isServiceRestart_483_, v___x_486_);
if (v___x_497_ == 0)
{
return v___x_492_;
}
else
{
uint8_t v___x_498_;
v___x_498_ = lean_uint8_dec_eq(v_withinHorizon_484_, v___x_486_);
if (v___x_498_ == 0)
{
return v___x_492_;
}
else
{
uint8_t v___x_499_;
v___x_499_ = lean_uint8_dec_eq(v_liveRetryExists_485_, v___x_492_);
if (v___x_499_ == 0)
{
return v___x_492_;
}
else
{
uint8_t v___x_500_;
v___x_500_ = 3;
return v___x_500_;
}
}
}
}
}
else
{
uint8_t v___x_501_;
v___x_501_ = lean_uint8_dec_eq(v_hasEvents_481_, v___x_492_);
if (v___x_501_ == 0)
{
return v___x_492_;
}
else
{
uint8_t v___x_502_;
v___x_502_ = lean_uint8_dec_eq(v_alreadyOrphaned_482_, v___x_492_);
if (v___x_502_ == 0)
{
return v___x_492_;
}
else
{
uint8_t v___x_503_;
v___x_503_ = 2;
return v___x_503_;
}
}
}
}
else
{
uint8_t v___x_504_;
v___x_504_ = lean_uint8_dec_eq(v_isAssistantMode_476_, v___x_492_);
if (v___x_504_ == 0)
{
return v___x_492_;
}
else
{
uint8_t v___x_505_;
v___x_505_ = lean_uint8_dec_eq(v_recentlyUpdated_480_, v___x_492_);
if (v___x_505_ == 0)
{
return v___x_492_;
}
else
{
return v___x_486_;
}
}
}
}
else
{
uint8_t v___x_506_;
v___x_506_ = 0;
return v___x_506_;
}
}
else
{
uint8_t v___x_507_;
v___x_507_ = 0;
return v___x_507_;
}
}
else
{
uint8_t v___x_508_;
v___x_508_ = 0;
return v___x_508_;
}
}
else
{
uint8_t v___x_509_;
v___x_509_ = 0;
return v___x_509_;
}
}
else
{
uint8_t v___x_510_;
v___x_510_ = 0;
return v___x_510_;
}
}
}

LEAN_EXPORT uint32_t orb_queue_step(uint8_t v_deliveryOutcome_539_, uint8_t v_durablyStarted_540_){
_start:
{
uint8_t v___x_546_; uint8_t v___x_547_;
v___x_546_ = 0;
v___x_547_ = lean_uint8_dec_eq(v_deliveryOutcome_539_, v___x_546_);
if (v___x_547_ == 0)
{
goto v___jp_541_;
}
else
{
uint8_t v___x_548_; uint8_t v___x_549_;
v___x_548_ = 1;
v___x_549_ = lean_uint8_dec_eq(v_durablyStarted_540_, v___x_548_);
if (v___x_549_ == 0)
{
goto v___jp_541_;
}
else
{
uint32_t v___x_550_;
v___x_550_ = 256;
return v___x_550_;
}
}
v___jp_541_:
{
uint8_t v___x_542_; uint8_t v___x_543_;
v___x_542_ = 2;
v___x_543_ = lean_uint8_dec_eq(v_deliveryOutcome_539_, v___x_542_);
if (v___x_543_ == 0)
{
uint32_t v___x_544_;
v___x_544_ = 1;
return v___x_544_;
}
else
{
uint32_t v___x_545_;
v___x_545_ = 65537;
return v___x_545_;
}
}
}
}

LEAN_EXPORT uint8_t orb_vm_step(uint8_t v_op_557_, uint8_t v_sizeRank_558_, uint8_t v_maxSizeRank_559_, uint8_t v_secretProjected_560_, uint8_t v_ttlExpired_561_, uint8_t v_busy_562_, uint8_t v_ownerEnded_563_, uint8_t v_idleExpired_564_, uint32_t v_activeCount_565_, uint32_t v_maxConcurrent_566_, uint32_t v_ttlMinutes_567_, uint32_t v_maxTtlMinutes_568_, uint32_t v_jobMemPct_569_, uint64_t v_spentPlusNewCents_570_, uint64_t v_dailyCapCents_571_){
_start:
{
uint8_t v___x_572_; uint8_t v___x_573_;
v___x_572_ = 0;
v___x_573_ = lean_uint8_dec_eq(v_op_557_, v___x_572_);
if (v___x_573_ == 0)
{
uint8_t v___x_574_; uint8_t v___x_575_;
v___x_574_ = 1;
v___x_575_ = lean_uint8_dec_eq(v_ttlExpired_561_, v___x_574_);
if (v___x_575_ == 0)
{
uint8_t v___x_576_;
v___x_576_ = lean_uint8_dec_eq(v_busy_562_, v___x_572_);
if (v___x_576_ == 0)
{
return v___x_572_;
}
else
{
uint8_t v___x_577_;
v___x_577_ = lean_uint8_dec_eq(v_ownerEnded_563_, v___x_574_);
if (v___x_577_ == 0)
{
uint8_t v___x_578_;
v___x_578_ = lean_uint8_dec_eq(v_idleExpired_564_, v___x_574_);
if (v___x_578_ == 0)
{
return v___x_572_;
}
else
{
return v___x_574_;
}
}
else
{
return v___x_574_;
}
}
}
else
{
return v___x_574_;
}
}
else
{
uint8_t v___x_579_;
v___x_579_ = lean_uint8_dec_le(v_sizeRank_558_, v_maxSizeRank_559_);
if (v___x_579_ == 0)
{
return v___x_572_;
}
else
{
uint8_t v___x_580_;
v___x_580_ = lean_uint32_dec_lt(v_activeCount_565_, v_maxConcurrent_566_);
if (v___x_580_ == 0)
{
return v___x_572_;
}
else
{
uint8_t v___x_581_;
v___x_581_ = lean_uint64_dec_le(v_spentPlusNewCents_570_, v_dailyCapCents_571_);
if (v___x_581_ == 0)
{
return v___x_572_;
}
else
{
uint32_t v___x_582_; uint8_t v___x_583_;
v___x_582_ = 5;
v___x_583_ = lean_uint32_dec_le(v___x_582_, v_ttlMinutes_567_);
if (v___x_583_ == 0)
{
return v___x_572_;
}
else
{
uint8_t v___x_584_;
v___x_584_ = lean_uint32_dec_le(v_ttlMinutes_567_, v_maxTtlMinutes_568_);
if (v___x_584_ == 0)
{
return v___x_572_;
}
else
{
uint32_t v___x_585_; uint8_t v___x_586_;
v___x_585_ = 90;
v___x_586_ = lean_uint32_dec_le(v_jobMemPct_569_, v___x_585_);
if (v___x_586_ == 0)
{
return v___x_572_;
}
else
{
uint8_t v___x_587_;
v___x_587_ = lean_uint8_dec_eq(v_secretProjected_560_, v___x_572_);
if (v___x_587_ == 0)
{
return v___x_572_;
}
else
{
uint8_t v___x_588_;
v___x_588_ = 1;
return v___x_588_;
}
}
}
}
}
}
}
}
}
}

LEAN_EXPORT uint32_t lp_orb_x2dspec_Orb_Kernel_accessStep___redArg(uint8_t v_sameOwner_621_, uint8_t v_isSelfOrChild_622_, uint8_t v_isReadTool_623_, uint8_t v_grantApproved_624_, uint8_t v_grantUnexpired_625_){
_start:
{
uint32_t v___y_627_; uint8_t v___x_630_; uint8_t v___x_631_;
v___x_630_ = 1;
v___x_631_ = lean_uint8_dec_eq(v_sameOwner_621_, v___x_630_);
if (v___x_631_ == 0)
{
goto v___jp_632_;
}
else
{
uint8_t v___x_641_;
v___x_641_ = lean_uint8_dec_eq(v_isSelfOrChild_622_, v___x_630_);
if (v___x_641_ == 0)
{
goto v___jp_632_;
}
else
{
uint32_t v___x_642_;
v___x_642_ = 65793;
return v___x_642_;
}
}
v___jp_626_:
{
uint32_t v___x_628_; uint32_t v___x_629_;
v___x_628_ = 256;
v___x_629_ = lean_uint32_lor(v___y_627_, v___x_628_);
return v___x_629_;
}
v___jp_632_:
{
if (v___x_631_ == 0)
{
uint32_t v___x_633_;
v___x_633_ = 0;
return v___x_633_;
}
else
{
uint8_t v___x_634_;
v___x_634_ = lean_uint8_dec_eq(v_grantApproved_624_, v___x_630_);
if (v___x_634_ == 0)
{
uint32_t v___x_635_;
v___x_635_ = 0;
return v___x_635_;
}
else
{
uint8_t v___x_636_;
v___x_636_ = lean_uint8_dec_eq(v_grantUnexpired_625_, v___x_630_);
if (v___x_636_ == 0)
{
uint32_t v___x_637_;
v___x_637_ = 0;
return v___x_637_;
}
else
{
uint8_t v___x_638_;
v___x_638_ = lean_uint8_dec_eq(v_isReadTool_623_, v___x_630_);
if (v___x_638_ == 0)
{
uint32_t v___x_639_;
v___x_639_ = 0;
v___y_627_ = v___x_639_;
goto v___jp_626_;
}
else
{
uint32_t v___x_640_;
v___x_640_ = 1;
v___y_627_ = v___x_640_;
goto v___jp_626_;
}
}
}
}
}
}
}

LEAN_EXPORT uint32_t orb_access_step(uint8_t v_sameOwner_655_, uint8_t v_isSelfOrChild_656_, uint8_t v_isReadTool_657_, uint8_t v_grantApproved_658_, uint8_t v_grantUnexpired_659_, uint8_t v___targetExists_660_){
_start:
{
uint32_t v___y_662_; uint8_t v___x_665_; uint8_t v___x_666_;
v___x_665_ = 1;
v___x_666_ = lean_uint8_dec_eq(v_sameOwner_655_, v___x_665_);
if (v___x_666_ == 0)
{
goto v___jp_667_;
}
else
{
uint8_t v___x_676_;
v___x_676_ = lean_uint8_dec_eq(v_isSelfOrChild_656_, v___x_665_);
if (v___x_676_ == 0)
{
goto v___jp_667_;
}
else
{
uint32_t v___x_677_;
v___x_677_ = 65793;
return v___x_677_;
}
}
v___jp_661_:
{
uint32_t v___x_663_; uint32_t v___x_664_;
v___x_663_ = 256;
v___x_664_ = lean_uint32_lor(v___y_662_, v___x_663_);
return v___x_664_;
}
v___jp_667_:
{
if (v___x_666_ == 0)
{
uint32_t v___x_668_;
v___x_668_ = 0;
return v___x_668_;
}
else
{
uint8_t v___x_669_;
v___x_669_ = lean_uint8_dec_eq(v_grantApproved_658_, v___x_665_);
if (v___x_669_ == 0)
{
uint32_t v___x_670_;
v___x_670_ = 0;
return v___x_670_;
}
else
{
uint8_t v___x_671_;
v___x_671_ = lean_uint8_dec_eq(v_grantUnexpired_659_, v___x_665_);
if (v___x_671_ == 0)
{
uint32_t v___x_672_;
v___x_672_ = 0;
return v___x_672_;
}
else
{
uint8_t v___x_673_;
v___x_673_ = lean_uint8_dec_eq(v_isReadTool_657_, v___x_665_);
if (v___x_673_ == 0)
{
uint32_t v___x_674_;
v___x_674_ = 0;
v___y_662_ = v___x_674_;
goto v___jp_661_;
}
else
{
uint32_t v___x_675_;
v___x_675_ = 1;
v___y_662_ = v___x_675_;
goto v___jp_661_;
}
}
}
}
}
}
}

LEAN_EXPORT uint32_t orb_workfold_step(uint8_t v_itemKind_692_, uint8_t v_isCumulative_693_, uint8_t v_isNonEmpty_694_, uint8_t v_toolAhead_695_, uint8_t v_nextIsTool_696_, uint8_t v_foldHasTool_697_){
_start:
{
uint8_t v___x_698_; uint8_t v___x_699_;
v___x_698_ = 3;
v___x_699_ = lean_uint8_dec_eq(v_itemKind_692_, v___x_698_);
if (v___x_699_ == 0)
{
uint8_t v___x_700_; uint8_t v___x_705_;
v___x_700_ = 1;
v___x_705_ = lean_uint8_dec_eq(v_itemKind_692_, v___x_700_);
if (v___x_705_ == 0)
{
uint8_t v___x_706_; uint8_t v___x_707_;
v___x_706_ = 2;
v___x_707_ = lean_uint8_dec_eq(v_itemKind_692_, v___x_706_);
if (v___x_707_ == 0)
{
uint32_t v___x_708_;
v___x_708_ = 0;
return v___x_708_;
}
else
{
uint8_t v___x_709_; uint8_t v___x_710_;
v___x_709_ = 0;
v___x_710_ = lean_uint8_dec_eq(v_isCumulative_693_, v___x_709_);
if (v___x_710_ == 0)
{
uint32_t v___x_711_;
v___x_711_ = 0;
return v___x_711_;
}
else
{
uint8_t v___x_712_;
v___x_712_ = lean_uint8_dec_eq(v_isNonEmpty_694_, v___x_700_);
if (v___x_712_ == 0)
{
uint32_t v___x_713_;
v___x_713_ = 0;
return v___x_713_;
}
else
{
uint8_t v___x_714_;
v___x_714_ = lean_uint8_dec_eq(v_toolAhead_695_, v___x_700_);
if (v___x_714_ == 0)
{
uint32_t v___x_715_;
v___x_715_ = 0;
return v___x_715_;
}
else
{
uint8_t v___x_716_;
v___x_716_ = lean_uint8_dec_eq(v_foldHasTool_697_, v___x_700_);
if (v___x_716_ == 0)
{
uint8_t v___x_717_;
v___x_717_ = lean_uint8_dec_eq(v_nextIsTool_696_, v___x_700_);
if (v___x_717_ == 0)
{
uint32_t v___x_718_;
v___x_718_ = 0;
return v___x_718_;
}
else
{
goto v___jp_701_;
}
}
else
{
goto v___jp_701_;
}
}
}
}
}
}
else
{
uint8_t v___x_719_;
v___x_719_ = lean_uint8_dec_eq(v_foldHasTool_697_, v___x_700_);
if (v___x_719_ == 0)
{
uint32_t v___x_720_;
v___x_720_ = 1;
return v___x_720_;
}
else
{
uint32_t v___x_721_;
v___x_721_ = 257;
return v___x_721_;
}
}
v___jp_701_:
{
uint8_t v___x_702_;
v___x_702_ = lean_uint8_dec_eq(v_foldHasTool_697_, v___x_700_);
if (v___x_702_ == 0)
{
uint32_t v___x_703_;
v___x_703_ = 1;
return v___x_703_;
}
else
{
uint32_t v___x_704_;
v___x_704_ = 257;
return v___x_704_;
}
}
}
else
{
uint32_t v___x_722_;
v___x_722_ = 257;
return v___x_722_;
}
}
}

LEAN_EXPORT uint8_t orb_taskcard_step(uint8_t v_turnEnded_737_, uint8_t v_allClosed_738_, uint8_t v_turnOutcomeFinished_739_){
_start:
{
uint8_t v___x_740_; uint8_t v___x_741_;
v___x_740_ = 0;
v___x_741_ = lean_uint8_dec_eq(v_turnEnded_737_, v___x_740_);
if (v___x_741_ == 0)
{
uint8_t v___x_742_; uint8_t v___x_743_;
v___x_742_ = 1;
v___x_743_ = lean_uint8_dec_eq(v_allClosed_738_, v___x_742_);
if (v___x_743_ == 0)
{
uint8_t v___x_744_;
v___x_744_ = lean_uint8_dec_eq(v_turnOutcomeFinished_739_, v___x_742_);
if (v___x_744_ == 0)
{
uint8_t v___x_745_;
v___x_745_ = 3;
return v___x_745_;
}
else
{
uint8_t v___x_746_;
v___x_746_ = 2;
return v___x_746_;
}
}
else
{
return v___x_742_;
}
}
else
{
return v___x_740_;
}
}
}

LEAN_EXPORT uint32_t orb_sidebar_visibility(uint8_t v_matchesFilter_755_, uint8_t v_hasVisibleDescendant_756_, uint8_t v_isAcknowledged_757_, uint8_t v_hasParent_758_, uint8_t v_isFork_759_, uint8_t v_parentReachesSelf_760_){
_start:
{
uint32_t v___y_762_; uint32_t v___y_763_; uint32_t v___y_764_; uint32_t v___y_768_; uint32_t v___y_769_; uint8_t v___x_771_; uint32_t v___y_773_; uint32_t v___y_774_; uint32_t v___y_781_; uint32_t v___y_784_; uint8_t v___x_791_;
v___x_771_ = 1;
v___x_791_ = lean_uint8_dec_eq(v_matchesFilter_755_, v___x_771_);
if (v___x_791_ == 0)
{
uint8_t v___x_792_;
v___x_792_ = lean_uint8_dec_eq(v_hasVisibleDescendant_756_, v___x_771_);
if (v___x_792_ == 0)
{
uint32_t v___x_793_;
v___x_793_ = 0;
v___y_784_ = v___x_793_;
goto v___jp_783_;
}
else
{
goto v___jp_789_;
}
}
else
{
goto v___jp_789_;
}
v___jp_761_:
{
uint32_t v___x_765_; uint32_t v___x_766_;
v___x_765_ = lean_uint32_lor(v___y_763_, v___y_762_);
v___x_766_ = lean_uint32_lor(v___x_765_, v___y_764_);
return v___x_766_;
}
v___jp_767_:
{
uint32_t v___x_770_;
v___x_770_ = 0;
v___y_762_ = v___y_768_;
v___y_763_ = v___y_769_;
v___y_764_ = v___x_770_;
goto v___jp_761_;
}
v___jp_772_:
{
uint8_t v___x_775_;
v___x_775_ = lean_uint8_dec_eq(v_hasParent_758_, v___x_771_);
if (v___x_775_ == 0)
{
v___y_768_ = v___y_774_;
v___y_769_ = v___y_773_;
goto v___jp_767_;
}
else
{
uint8_t v___x_776_; uint8_t v___x_777_;
v___x_776_ = 0;
v___x_777_ = lean_uint8_dec_eq(v_isFork_759_, v___x_776_);
if (v___x_777_ == 0)
{
v___y_768_ = v___y_774_;
v___y_769_ = v___y_773_;
goto v___jp_767_;
}
else
{
uint8_t v___x_778_;
v___x_778_ = lean_uint8_dec_eq(v_parentReachesSelf_760_, v___x_776_);
if (v___x_778_ == 0)
{
v___y_768_ = v___y_774_;
v___y_769_ = v___y_773_;
goto v___jp_767_;
}
else
{
uint32_t v___x_779_;
v___x_779_ = 65536;
v___y_762_ = v___y_774_;
v___y_763_ = v___y_773_;
v___y_764_ = v___x_779_;
goto v___jp_761_;
}
}
}
}
v___jp_780_:
{
uint32_t v___x_782_;
v___x_782_ = 0;
v___y_773_ = v___y_781_;
v___y_774_ = v___x_782_;
goto v___jp_772_;
}
v___jp_783_:
{
uint8_t v___x_785_;
v___x_785_ = lean_uint8_dec_eq(v_isAcknowledged_757_, v___x_771_);
if (v___x_785_ == 0)
{
v___y_781_ = v___y_784_;
goto v___jp_780_;
}
else
{
uint32_t v___x_786_; uint8_t v___x_787_;
v___x_786_ = 0;
v___x_787_ = lean_uint32_dec_eq(v___y_784_, v___x_786_);
if (v___x_787_ == 0)
{
v___y_781_ = v___y_784_;
goto v___jp_780_;
}
else
{
uint32_t v___x_788_;
v___x_788_ = 256;
v___y_773_ = v___y_784_;
v___y_774_ = v___x_788_;
goto v___jp_772_;
}
}
}
v___jp_789_:
{
uint32_t v___x_790_;
v___x_790_ = 1;
v___y_784_ = v___x_790_;
goto v___jp_783_;
}
}
}

LEAN_EXPORT uint32_t orb_admission_step(uint8_t v_recoveryPhase_808_, uint8_t v_isQuiescent_809_, uint8_t v_reservedTagForged_810_, uint64_t v_emergencyPlusCandBytes_811_, uint64_t v_freeDiskBytes_812_){
_start:
{
uint8_t v___x_813_; uint8_t v___x_814_;
v___x_813_ = 1;
v___x_814_ = lean_uint8_dec_eq(v_recoveryPhase_808_, v___x_813_);
if (v___x_814_ == 0)
{
uint8_t v___x_815_; uint8_t v___x_816_;
v___x_815_ = 2;
v___x_816_ = lean_uint8_dec_eq(v_recoveryPhase_808_, v___x_815_);
if (v___x_816_ == 0)
{
uint8_t v___x_817_;
v___x_817_ = lean_uint8_dec_eq(v_isQuiescent_809_, v___x_813_);
if (v___x_817_ == 0)
{
uint32_t v___x_818_;
v___x_818_ = 0;
return v___x_818_;
}
else
{
uint8_t v___x_819_; uint8_t v___x_820_;
v___x_819_ = 0;
v___x_820_ = lean_uint8_dec_eq(v_reservedTagForged_810_, v___x_819_);
if (v___x_820_ == 0)
{
uint32_t v___x_821_;
v___x_821_ = 0;
return v___x_821_;
}
else
{
uint8_t v___x_822_;
v___x_822_ = lean_uint64_dec_le(v_emergencyPlusCandBytes_811_, v_freeDiskBytes_812_);
if (v___x_822_ == 0)
{
uint32_t v___x_823_;
v___x_823_ = 0;
return v___x_823_;
}
else
{
uint32_t v___x_824_;
v___x_824_ = 1;
return v___x_824_;
}
}
}
}
else
{
uint32_t v___x_825_;
v___x_825_ = 65536;
return v___x_825_;
}
}
else
{
uint32_t v___x_826_;
v___x_826_ = 256;
return v___x_826_;
}
}
}

LEAN_EXPORT uint64_t orb_account_cooldown_secs(uint64_t v_baseSecs_839_, uint64_t v_maxSecs_840_, uint32_t v_consecutive_841_){
_start:
{
uint64_t v___x_842_; uint64_t v___y_844_; uint64_t v___y_845_; uint32_t v___y_846_; uint64_t v___y_853_; uint64_t v___y_854_; uint32_t v___y_855_; uint64_t v___y_859_; uint64_t v___y_860_; uint64_t v___y_866_; uint8_t v___x_868_;
v___x_842_ = 1ULL;
v___x_868_ = lean_uint64_dec_le(v___x_842_, v_baseSecs_839_);
if (v___x_868_ == 0)
{
uint64_t v___x_869_;
v___x_869_ = 600ULL;
v___y_866_ = v___x_869_;
goto v___jp_865_;
}
else
{
v___y_866_ = v_baseSecs_839_;
goto v___jp_865_;
}
v___jp_843_:
{
uint64_t v_exp_847_; uint64_t v_factor_848_; uint64_t v___x_849_; uint8_t v___x_850_;
v_exp_847_ = lean_uint32_to_uint64(v___y_846_);
v_factor_848_ = lean_uint64_shift_left(v___x_842_, v_exp_847_);
v___x_849_ = lean_uint64_div(v___y_844_, v_factor_848_);
v___x_850_ = lean_uint64_dec_lt(v___x_849_, v___y_845_);
if (v___x_850_ == 0)
{
uint64_t v___x_851_;
v___x_851_ = lean_uint64_mul(v___y_845_, v_factor_848_);
return v___x_851_;
}
else
{
return v___y_844_;
}
}
v___jp_852_:
{
uint32_t v___x_856_; uint8_t v___x_857_;
v___x_856_ = 20;
v___x_857_ = lean_uint32_dec_lt(v___x_856_, v___y_855_);
if (v___x_857_ == 0)
{
v___y_844_ = v___y_853_;
v___y_845_ = v___y_854_;
v___y_846_ = v___y_855_;
goto v___jp_843_;
}
else
{
v___y_844_ = v___y_853_;
v___y_845_ = v___y_854_;
v___y_846_ = v___x_856_;
goto v___jp_843_;
}
}
v___jp_858_:
{
uint32_t v___x_861_; uint8_t v___x_862_;
v___x_861_ = 1;
v___x_862_ = lean_uint32_dec_lt(v___x_861_, v_consecutive_841_);
if (v___x_862_ == 0)
{
uint32_t v___x_863_;
v___x_863_ = 0;
v___y_853_ = v___y_860_;
v___y_854_ = v___y_859_;
v___y_855_ = v___x_863_;
goto v___jp_852_;
}
else
{
uint32_t v___x_864_;
v___x_864_ = lean_uint32_sub(v_consecutive_841_, v___x_861_);
v___y_853_ = v___y_860_;
v___y_854_ = v___y_859_;
v___y_855_ = v___x_864_;
goto v___jp_852_;
}
}
v___jp_865_:
{
uint8_t v___x_867_;
v___x_867_ = lean_uint64_dec_lt(v___y_866_, v_maxSecs_840_);
if (v___x_867_ == 0)
{
v___y_859_ = v___y_866_;
v___y_860_ = v___y_866_;
goto v___jp_858_;
}
else
{
v___y_859_ = v___y_866_;
v___y_860_ = v_maxSecs_840_;
goto v___jp_858_;
}
}
}
}

LEAN_EXPORT uint64_t orb_cost_cents_step(uint64_t v_inputTokens_878_, uint64_t v_outputTokens_879_, uint64_t v_cacheCreateTokens_880_, uint64_t v_cacheReadTokens_881_, uint64_t v_inputNano_882_, uint64_t v_outputNano_883_, uint64_t v_cacheCreateNano_884_, uint64_t v_cacheReadNano_885_){
_start:
{
uint64_t v___y_887_; uint8_t v___x_899_;
v___x_899_ = lean_uint64_dec_le(v_cacheCreateTokens_880_, v_inputTokens_878_);
if (v___x_899_ == 0)
{
uint64_t v___x_900_;
v___x_900_ = 0ULL;
v___y_887_ = v___x_900_;
goto v___jp_886_;
}
else
{
uint64_t v___x_901_;
v___x_901_ = lean_uint64_sub(v_inputTokens_878_, v_cacheCreateTokens_880_);
v___y_887_ = v___x_901_;
goto v___jp_886_;
}
v___jp_886_:
{
uint64_t v___x_888_; uint64_t v___x_889_; uint64_t v___x_890_; uint64_t v___x_891_; uint64_t v___x_892_; uint64_t v___x_893_; uint64_t v_totalNano_894_; uint64_t v___x_895_; uint64_t v___x_896_; uint64_t v___x_897_; uint64_t v___x_898_;
v___x_888_ = lean_uint64_mul(v___y_887_, v_inputNano_882_);
v___x_889_ = lean_uint64_mul(v_outputTokens_879_, v_outputNano_883_);
v___x_890_ = lean_uint64_add(v___x_888_, v___x_889_);
v___x_891_ = lean_uint64_mul(v_cacheCreateTokens_880_, v_cacheCreateNano_884_);
v___x_892_ = lean_uint64_add(v___x_890_, v___x_891_);
v___x_893_ = lean_uint64_mul(v_cacheReadTokens_881_, v_cacheReadNano_885_);
v_totalNano_894_ = lean_uint64_add(v___x_892_, v___x_893_);
v___x_895_ = 5000000ULL;
v___x_896_ = lean_uint64_add(v_totalNano_894_, v___x_895_);
v___x_897_ = 10000000ULL;
v___x_898_ = lean_uint64_div(v___x_896_, v___x_897_);
return v___x_898_;
}
}
}

LEAN_EXPORT uint8_t orb_stream_loop_step(uint8_t v_cancelledOrTimedOut_920_, uint8_t v_hashCollision_921_, uint32_t v_windowLen_922_, uint32_t v_minLen_923_, uint32_t v_repeats_924_, uint32_t v_nonOverlappingCount_925_, uint32_t v_distinctWords4Plus_926_, uint64_t v_comparisons_927_, uint64_t v_comparisonBudget_928_){
_start:
{
uint8_t v___x_929_; uint8_t v___x_930_;
v___x_929_ = 1;
v___x_930_ = lean_uint8_dec_eq(v_cancelledOrTimedOut_920_, v___x_929_);
if (v___x_930_ == 0)
{
uint32_t v___x_931_; uint8_t v___x_932_;
v___x_931_ = 256;
v___x_932_ = lean_uint32_dec_lt(v___x_931_, v_minLen_923_);
if (v___x_932_ == 0)
{
uint8_t v___x_933_;
v___x_933_ = lean_uint64_dec_lt(v_comparisonBudget_928_, v_comparisons_927_);
if (v___x_933_ == 0)
{
uint32_t v___x_934_; uint8_t v___x_935_;
v___x_934_ = 0;
v___x_935_ = lean_uint32_dec_eq(v_minLen_923_, v___x_934_);
if (v___x_935_ == 0)
{
uint32_t v___x_936_; uint8_t v___x_937_;
v___x_936_ = 2;
v___x_937_ = lean_uint32_dec_lt(v_repeats_924_, v___x_936_);
if (v___x_937_ == 0)
{
uint32_t v___x_938_; uint8_t v___x_939_;
v___x_938_ = lean_uint32_mul(v_minLen_923_, v_repeats_924_);
v___x_939_ = lean_uint32_dec_lt(v_windowLen_922_, v___x_938_);
if (v___x_939_ == 0)
{
uint8_t v___x_940_;
v___x_940_ = lean_uint8_dec_eq(v_hashCollision_921_, v___x_929_);
if (v___x_940_ == 0)
{
uint8_t v___x_941_;
v___x_941_ = lean_uint32_dec_le(v_repeats_924_, v_nonOverlappingCount_925_);
if (v___x_941_ == 0)
{
uint8_t v___x_942_;
v___x_942_ = 0;
return v___x_942_;
}
else
{
uint8_t v___x_943_;
v___x_943_ = lean_uint32_dec_le(v___x_936_, v_distinctWords4Plus_926_);
if (v___x_943_ == 0)
{
uint8_t v___x_944_;
v___x_944_ = 0;
return v___x_944_;
}
else
{
return v___x_929_;
}
}
}
else
{
uint8_t v___x_945_;
v___x_945_ = 2;
return v___x_945_;
}
}
else
{
uint8_t v___x_946_;
v___x_946_ = 0;
return v___x_946_;
}
}
else
{
uint8_t v___x_947_;
v___x_947_ = 0;
return v___x_947_;
}
}
else
{
uint8_t v___x_948_;
v___x_948_ = 0;
return v___x_948_;
}
}
else
{
uint8_t v___x_949_;
v___x_949_ = 2;
return v___x_949_;
}
}
else
{
uint8_t v___x_950_;
v___x_950_ = 2;
return v___x_950_;
}
}
else
{
uint8_t v___x_951_;
v___x_951_ = 2;
return v___x_951_;
}
}
}

LEAN_EXPORT uint32_t orb_job_ledger_step(uint8_t v_isAcceptedRemoteBuild_972_, uint8_t v_expectsContinuation_973_, uint8_t v_newerTerminalExists_974_, uint8_t v_newerAmbiguousTentative_975_){
_start:
{
uint8_t v___x_976_; uint32_t v___y_978_; uint8_t v___x_985_;
v___x_976_ = 1;
v___x_985_ = lean_uint8_dec_eq(v_newerTerminalExists_974_, v___x_976_);
if (v___x_985_ == 0)
{
uint8_t v___x_986_;
v___x_986_ = lean_uint8_dec_eq(v_newerAmbiguousTentative_975_, v___x_976_);
if (v___x_986_ == 0)
{
uint32_t v___x_987_;
v___x_987_ = 0;
v___y_978_ = v___x_987_;
goto v___jp_977_;
}
else
{
uint32_t v___x_988_;
v___x_988_ = 256;
v___y_978_ = v___x_988_;
goto v___jp_977_;
}
}
else
{
uint32_t v___x_989_;
v___x_989_ = 512;
v___y_978_ = v___x_989_;
goto v___jp_977_;
}
v___jp_977_:
{
uint8_t v___x_979_;
v___x_979_ = lean_uint8_dec_eq(v_isAcceptedRemoteBuild_972_, v___x_976_);
if (v___x_979_ == 0)
{
return v___y_978_;
}
else
{
uint8_t v___x_980_;
v___x_980_ = lean_uint8_dec_eq(v_expectsContinuation_973_, v___x_976_);
if (v___x_980_ == 0)
{
return v___y_978_;
}
else
{
uint32_t v___x_981_; uint8_t v___x_982_;
v___x_981_ = 0;
v___x_982_ = lean_uint32_dec_eq(v___y_978_, v___x_981_);
if (v___x_982_ == 0)
{
return v___y_978_;
}
else
{
uint32_t v___x_983_; uint32_t v___x_984_;
v___x_983_ = 1;
v___x_984_ = lean_uint32_lor(v___x_983_, v___y_978_);
return v___x_984_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_proc_liveness_step(uint8_t v_procMissing_1000_, uint8_t v_procReadError_1001_, uint8_t v_isZombieOrDeadState_1002_, uint8_t v_hasExpectedTicks_1003_, uint32_t v_fieldsAfterComm_1004_, uint64_t v_expectedStartTicks_1005_, uint64_t v_actualStartTicks_1006_){
_start:
{
uint8_t v___x_1007_; uint8_t v___x_1008_;
v___x_1007_ = 1;
v___x_1008_ = lean_uint8_dec_eq(v_procMissing_1000_, v___x_1007_);
if (v___x_1008_ == 0)
{
uint8_t v___x_1009_;
v___x_1009_ = lean_uint8_dec_eq(v_procReadError_1001_, v___x_1007_);
if (v___x_1009_ == 0)
{
uint8_t v___x_1010_;
v___x_1010_ = lean_uint8_dec_eq(v_isZombieOrDeadState_1002_, v___x_1007_);
if (v___x_1010_ == 0)
{
uint32_t v___x_1011_; uint8_t v___x_1012_;
v___x_1011_ = 20;
v___x_1012_ = lean_uint32_dec_lt(v_fieldsAfterComm_1004_, v___x_1011_);
if (v___x_1012_ == 0)
{
uint8_t v___x_1013_;
v___x_1013_ = lean_uint8_dec_eq(v_hasExpectedTicks_1003_, v___x_1007_);
if (v___x_1013_ == 0)
{
return v___x_1007_;
}
else
{
uint8_t v___x_1014_;
v___x_1014_ = lean_uint64_dec_eq(v_actualStartTicks_1006_, v_expectedStartTicks_1005_);
if (v___x_1014_ == 0)
{
uint8_t v___x_1015_;
v___x_1015_ = 0;
return v___x_1015_;
}
else
{
return v___x_1007_;
}
}
}
else
{
uint8_t v___x_1016_;
v___x_1016_ = 0;
return v___x_1016_;
}
}
else
{
uint8_t v___x_1017_;
v___x_1017_ = 0;
return v___x_1017_;
}
}
else
{
uint8_t v___x_1018_;
v___x_1018_ = 2;
return v___x_1018_;
}
}
else
{
uint8_t v___x_1019_;
v___x_1019_ = 0;
return v___x_1019_;
}
}
}

LEAN_EXPORT uint8_t orb_pr_gate_step(uint8_t v_merged_1036_, uint8_t v_draft_1037_, uint8_t v_closed_1038_, uint8_t v_exactHead_1039_, uint8_t v_actionRequired_1040_, uint8_t v_blocked_1041_, uint8_t v_behind_1042_, uint8_t v_conflicting_1043_, uint8_t v_checksGreen_1044_, uint8_t v_workflowsGreen_1045_){
_start:
{
uint8_t v___x_1046_; uint8_t v___x_1047_;
v___x_1046_ = 1;
v___x_1047_ = lean_uint8_dec_eq(v_merged_1036_, v___x_1046_);
if (v___x_1047_ == 0)
{
uint8_t v___x_1048_;
v___x_1048_ = lean_uint8_dec_eq(v_draft_1037_, v___x_1046_);
if (v___x_1048_ == 0)
{
uint8_t v___x_1049_;
v___x_1049_ = lean_uint8_dec_eq(v_closed_1038_, v___x_1046_);
if (v___x_1049_ == 0)
{
uint8_t v___x_1050_; uint8_t v___x_1051_;
v___x_1050_ = 0;
v___x_1051_ = lean_uint8_dec_eq(v_exactHead_1039_, v___x_1050_);
if (v___x_1051_ == 0)
{
uint8_t v___x_1052_;
v___x_1052_ = lean_uint8_dec_eq(v_actionRequired_1040_, v___x_1046_);
if (v___x_1052_ == 0)
{
uint8_t v___x_1053_;
v___x_1053_ = lean_uint8_dec_eq(v_blocked_1041_, v___x_1046_);
if (v___x_1053_ == 0)
{
uint8_t v___x_1054_;
v___x_1054_ = lean_uint8_dec_eq(v_behind_1042_, v___x_1046_);
if (v___x_1054_ == 0)
{
uint8_t v___x_1055_;
v___x_1055_ = lean_uint8_dec_eq(v_conflicting_1043_, v___x_1046_);
if (v___x_1055_ == 0)
{
uint8_t v___x_1056_;
v___x_1056_ = lean_uint8_dec_eq(v_checksGreen_1044_, v___x_1046_);
if (v___x_1056_ == 0)
{
uint8_t v___x_1057_;
v___x_1057_ = 9;
return v___x_1057_;
}
else
{
uint8_t v___x_1058_;
v___x_1058_ = lean_uint8_dec_eq(v_workflowsGreen_1045_, v___x_1046_);
if (v___x_1058_ == 0)
{
uint8_t v___x_1059_;
v___x_1059_ = 9;
return v___x_1059_;
}
else
{
uint8_t v___x_1060_;
v___x_1060_ = 8;
return v___x_1060_;
}
}
}
else
{
uint8_t v___x_1061_;
v___x_1061_ = 7;
return v___x_1061_;
}
}
else
{
uint8_t v___x_1062_;
v___x_1062_ = 6;
return v___x_1062_;
}
}
else
{
uint8_t v___x_1063_;
v___x_1063_ = 5;
return v___x_1063_;
}
}
else
{
uint8_t v___x_1064_;
v___x_1064_ = 4;
return v___x_1064_;
}
}
else
{
uint8_t v___x_1065_;
v___x_1065_ = 3;
return v___x_1065_;
}
}
else
{
uint8_t v___x_1066_;
v___x_1066_ = 2;
return v___x_1066_;
}
}
else
{
return v___x_1046_;
}
}
else
{
uint8_t v___x_1067_;
v___x_1067_ = 0;
return v___x_1067_;
}
}
}

LEAN_EXPORT uint32_t orb_turn_summary_step(uint8_t v_rawStatus_1090_, uint8_t v_turnEnded_1091_, uint8_t v_allClosed_1092_, uint8_t v_turnOutcomeFinished_1093_){
_start:
{
uint32_t v___y_1095_; uint8_t v___y_1096_; uint32_t v___y_1097_; uint8_t v___y_1098_; uint8_t v___x_1106_; uint32_t v___y_1108_; uint8_t v___y_1109_; uint32_t v___y_1110_; uint8_t v___y_1118_; uint32_t v___y_1119_; uint8_t v___y_1125_; uint8_t v___x_1131_;
v___x_1106_ = 2;
v___x_1131_ = lean_uint8_dec_eq(v_rawStatus_1090_, v___x_1106_);
if (v___x_1131_ == 0)
{
uint8_t v___x_1132_; uint8_t v___x_1133_;
v___x_1132_ = 3;
v___x_1133_ = lean_uint8_dec_eq(v_rawStatus_1090_, v___x_1132_);
if (v___x_1133_ == 0)
{
uint8_t v___x_1134_; uint8_t v___x_1135_;
v___x_1134_ = 1;
v___x_1135_ = lean_uint8_dec_eq(v_rawStatus_1090_, v___x_1134_);
if (v___x_1135_ == 0)
{
goto v___jp_1129_;
}
else
{
uint8_t v___x_1136_; uint8_t v___x_1137_;
v___x_1136_ = 0;
v___x_1137_ = lean_uint8_dec_eq(v_turnEnded_1091_, v___x_1136_);
if (v___x_1137_ == 0)
{
goto v___jp_1129_;
}
else
{
v___y_1125_ = v___x_1134_;
goto v___jp_1124_;
}
}
}
else
{
v___y_1125_ = v___x_1132_;
goto v___jp_1124_;
}
}
else
{
v___y_1125_ = v___x_1106_;
goto v___jp_1124_;
}
v___jp_1094_:
{
uint32_t v___x_1099_; uint32_t v___x_1100_; uint32_t v_card_1101_; uint32_t v___x_1102_; uint32_t v___x_1103_; uint32_t v___x_1104_; uint32_t v___x_1105_;
v___x_1099_ = lean_uint8_to_uint32(v___y_1098_);
v___x_1100_ = 24;
v_card_1101_ = lean_uint32_shift_left(v___x_1099_, v___x_1100_);
v___x_1102_ = lean_uint8_to_uint32(v___y_1096_);
v___x_1103_ = lean_uint32_lor(v___x_1102_, v___y_1095_);
v___x_1104_ = lean_uint32_lor(v___x_1103_, v___y_1097_);
v___x_1105_ = lean_uint32_lor(v___x_1104_, v_card_1101_);
return v___x_1105_;
}
v___jp_1107_:
{
uint8_t v___x_1111_; uint8_t v___x_1112_;
v___x_1111_ = 0;
v___x_1112_ = lean_uint8_dec_eq(v_turnEnded_1091_, v___x_1111_);
if (v___x_1112_ == 0)
{
uint8_t v___x_1113_; uint8_t v___x_1114_;
v___x_1113_ = 1;
v___x_1114_ = lean_uint8_dec_eq(v_allClosed_1092_, v___x_1113_);
if (v___x_1114_ == 0)
{
uint8_t v___x_1115_;
v___x_1115_ = lean_uint8_dec_eq(v_turnOutcomeFinished_1093_, v___x_1113_);
if (v___x_1115_ == 0)
{
uint8_t v___x_1116_;
v___x_1116_ = 3;
v___y_1095_ = v___y_1108_;
v___y_1096_ = v___y_1109_;
v___y_1097_ = v___y_1110_;
v___y_1098_ = v___x_1116_;
goto v___jp_1094_;
}
else
{
v___y_1095_ = v___y_1108_;
v___y_1096_ = v___y_1109_;
v___y_1097_ = v___y_1110_;
v___y_1098_ = v___x_1106_;
goto v___jp_1094_;
}
}
else
{
v___y_1095_ = v___y_1108_;
v___y_1096_ = v___y_1109_;
v___y_1097_ = v___y_1110_;
v___y_1098_ = v___x_1113_;
goto v___jp_1094_;
}
}
else
{
v___y_1095_ = v___y_1108_;
v___y_1096_ = v___y_1109_;
v___y_1097_ = v___y_1110_;
v___y_1098_ = v___x_1111_;
goto v___jp_1094_;
}
}
v___jp_1117_:
{
uint8_t v___x_1120_; uint8_t v___x_1121_;
v___x_1120_ = 1;
v___x_1121_ = lean_uint8_dec_eq(v___y_1118_, v___x_1120_);
if (v___x_1121_ == 0)
{
uint32_t v___x_1122_;
v___x_1122_ = 0;
v___y_1108_ = v___y_1119_;
v___y_1109_ = v___y_1118_;
v___y_1110_ = v___x_1122_;
goto v___jp_1107_;
}
else
{
uint32_t v___x_1123_;
v___x_1123_ = 65536;
v___y_1108_ = v___y_1119_;
v___y_1109_ = v___y_1118_;
v___y_1110_ = v___x_1123_;
goto v___jp_1107_;
}
}
v___jp_1124_:
{
uint8_t v___x_1126_;
v___x_1126_ = lean_uint8_dec_eq(v___y_1125_, v___x_1106_);
if (v___x_1126_ == 0)
{
uint32_t v___x_1127_;
v___x_1127_ = 0;
v___y_1118_ = v___y_1125_;
v___y_1119_ = v___x_1127_;
goto v___jp_1117_;
}
else
{
uint32_t v___x_1128_;
v___x_1128_ = 256;
v___y_1118_ = v___y_1125_;
v___y_1119_ = v___x_1128_;
goto v___jp_1117_;
}
}
v___jp_1129_:
{
uint8_t v___x_1130_;
v___x_1130_ = 0;
v___y_1125_ = v___x_1130_;
goto v___jp_1124_;
}
}
}

LEAN_EXPORT uint64_t orb_usage_limit_status(uint8_t v_statusKind_1148_, uint8_t v_claimKind_1149_, uint8_t v_hasUtilization_1150_, uint8_t v_utilizationPct_1151_, uint8_t v_hasReset_1152_, uint64_t v_resetRemSecs_1153_){
_start:
{
uint64_t v___y_1155_; uint64_t v___y_1156_; uint64_t v___y_1165_; uint64_t v___y_1166_; uint64_t v___y_1170_; uint64_t v___y_1171_; uint64_t v___y_1172_; uint64_t v___y_1178_; uint64_t v___y_1179_; uint64_t v___y_1186_; uint8_t v___x_1188_; uint8_t v___x_1189_;
v___x_1188_ = 0;
v___x_1189_ = lean_uint8_dec_eq(v_statusKind_1148_, v___x_1188_);
if (v___x_1189_ == 0)
{
uint8_t v___x_1190_; uint64_t v___y_1192_; uint64_t v___y_1198_; uint8_t v___x_1204_;
v___x_1190_ = 1;
v___x_1204_ = lean_uint8_dec_eq(v_statusKind_1148_, v___x_1190_);
if (v___x_1204_ == 0)
{
uint8_t v___x_1205_; uint8_t v___x_1206_;
v___x_1205_ = 2;
v___x_1206_ = lean_uint8_dec_eq(v_statusKind_1148_, v___x_1205_);
if (v___x_1206_ == 0)
{
uint64_t v___x_1207_;
v___x_1207_ = 3ULL;
return v___x_1207_;
}
else
{
uint8_t v___x_1208_;
v___x_1208_ = lean_uint8_dec_eq(v_hasReset_1152_, v___x_1190_);
if (v___x_1208_ == 0)
{
uint64_t v___x_1209_;
v___x_1209_ = 2ULL;
return v___x_1209_;
}
else
{
uint64_t v___x_1210_; uint8_t v___x_1211_;
v___x_1210_ = 0ULL;
v___x_1211_ = lean_uint64_dec_lt(v___x_1210_, v_resetRemSecs_1153_);
if (v___x_1211_ == 0)
{
uint64_t v___x_1212_;
v___x_1212_ = 2ULL;
return v___x_1212_;
}
else
{
uint64_t v___x_1213_; uint64_t v_mins_1214_; uint64_t v___x_1215_; uint64_t v_hrs_1216_; uint64_t v___x_1217_; uint64_t v_days_1218_; uint8_t v___x_1219_; uint64_t v___y_1221_;
v___x_1213_ = 60ULL;
v_mins_1214_ = lean_uint64_div(v_resetRemSecs_1153_, v___x_1213_);
v___x_1215_ = 3600ULL;
v_hrs_1216_ = lean_uint64_div(v_resetRemSecs_1153_, v___x_1215_);
v___x_1217_ = 86400ULL;
v_days_1218_ = lean_uint64_div(v_resetRemSecs_1153_, v___x_1217_);
v___x_1219_ = lean_uint64_dec_lt(v_mins_1214_, v___x_1213_);
if (v___x_1219_ == 0)
{
uint64_t v___x_1226_; uint8_t v___x_1227_;
v___x_1226_ = 48ULL;
v___x_1227_ = lean_uint64_dec_lt(v_hrs_1216_, v___x_1226_);
if (v___x_1227_ == 0)
{
uint64_t v___x_1228_;
v___x_1228_ = 3ULL;
v___y_1221_ = v___x_1228_;
goto v___jp_1220_;
}
else
{
uint64_t v___x_1229_;
v___x_1229_ = 2ULL;
v___y_1221_ = v___x_1229_;
goto v___jp_1220_;
}
}
else
{
uint64_t v___x_1230_;
v___x_1230_ = 1ULL;
v___y_1221_ = v___x_1230_;
goto v___jp_1220_;
}
v___jp_1220_:
{
if (v___x_1219_ == 0)
{
uint64_t v___x_1222_; uint8_t v___x_1223_;
v___x_1222_ = 48ULL;
v___x_1223_ = lean_uint64_dec_lt(v_hrs_1216_, v___x_1222_);
if (v___x_1223_ == 0)
{
v___y_1165_ = v___y_1221_;
v___y_1166_ = v_days_1218_;
goto v___jp_1164_;
}
else
{
v___y_1165_ = v___y_1221_;
v___y_1166_ = v_hrs_1216_;
goto v___jp_1164_;
}
}
else
{
uint64_t v___x_1224_; uint8_t v___x_1225_;
v___x_1224_ = 1ULL;
v___x_1225_ = lean_uint64_dec_le(v___x_1224_, v_mins_1214_);
if (v___x_1225_ == 0)
{
v___y_1165_ = v___y_1221_;
v___y_1166_ = v___x_1224_;
goto v___jp_1164_;
}
else
{
v___y_1165_ = v___y_1221_;
v___y_1166_ = v_mins_1214_;
goto v___jp_1164_;
}
}
}
}
}
}
}
else
{
uint8_t v___x_1231_;
v___x_1231_ = lean_uint8_dec_le(v___x_1190_, v_claimKind_1149_);
if (v___x_1231_ == 0)
{
goto v___jp_1202_;
}
else
{
uint8_t v___x_1232_; uint8_t v___x_1233_;
v___x_1232_ = 4;
v___x_1233_ = lean_uint8_dec_le(v_claimKind_1149_, v___x_1232_);
if (v___x_1233_ == 0)
{
goto v___jp_1202_;
}
else
{
uint64_t v___x_1234_; uint64_t v___x_1235_; uint64_t v___x_1236_;
v___x_1234_ = lean_uint8_to_uint64(v_claimKind_1149_);
v___x_1235_ = 8ULL;
v___x_1236_ = lean_uint64_shift_left(v___x_1234_, v___x_1235_);
v___y_1198_ = v___x_1236_;
goto v___jp_1197_;
}
}
}
v___jp_1191_:
{
uint8_t v___x_1193_;
v___x_1193_ = lean_uint8_dec_eq(v_hasUtilization_1150_, v___x_1190_);
if (v___x_1193_ == 0)
{
v___y_1186_ = v___y_1192_;
goto v___jp_1185_;
}
else
{
uint8_t v___x_1194_; uint8_t v___x_1195_;
v___x_1194_ = 100;
v___x_1195_ = lean_uint8_dec_le(v_utilizationPct_1151_, v___x_1194_);
if (v___x_1195_ == 0)
{
v___y_1186_ = v___y_1192_;
goto v___jp_1185_;
}
else
{
uint64_t v___x_1196_;
v___x_1196_ = 65536ULL;
v___y_1178_ = v___y_1192_;
v___y_1179_ = v___x_1196_;
goto v___jp_1177_;
}
}
}
v___jp_1197_:
{
uint8_t v___x_1199_;
v___x_1199_ = lean_uint8_dec_eq(v_claimKind_1149_, v___x_1190_);
if (v___x_1199_ == 0)
{
uint8_t v___x_1200_; uint8_t v___x_1201_;
v___x_1200_ = 2;
v___x_1201_ = lean_uint8_dec_eq(v_claimKind_1149_, v___x_1200_);
if (v___x_1201_ == 0)
{
v___y_1186_ = v___y_1198_;
goto v___jp_1185_;
}
else
{
v___y_1192_ = v___y_1198_;
goto v___jp_1191_;
}
}
else
{
v___y_1192_ = v___y_1198_;
goto v___jp_1191_;
}
}
v___jp_1202_:
{
uint64_t v___x_1203_;
v___x_1203_ = 0ULL;
v___y_1198_ = v___x_1203_;
goto v___jp_1197_;
}
}
else
{
uint64_t v___x_1237_;
v___x_1237_ = 0ULL;
return v___x_1237_;
}
v___jp_1154_:
{
uint64_t v___x_1157_; uint64_t v___x_1158_; uint64_t v___x_1159_; uint64_t v___x_1160_; uint64_t v___x_1161_; uint64_t v___x_1162_; uint64_t v___x_1163_;
v___x_1157_ = 2ULL;
v___x_1158_ = 32ULL;
v___x_1159_ = lean_uint64_shift_left(v___y_1155_, v___x_1158_);
v___x_1160_ = lean_uint64_lor(v___x_1157_, v___x_1159_);
v___x_1161_ = 40ULL;
v___x_1162_ = lean_uint64_shift_left(v___y_1156_, v___x_1161_);
v___x_1163_ = lean_uint64_lor(v___x_1160_, v___x_1162_);
return v___x_1163_;
}
v___jp_1164_:
{
uint64_t v___x_1167_; uint8_t v___x_1168_;
v___x_1167_ = 16777215ULL;
v___x_1168_ = lean_uint64_dec_lt(v___x_1167_, v___y_1166_);
if (v___x_1168_ == 0)
{
v___y_1155_ = v___y_1165_;
v___y_1156_ = v___y_1166_;
goto v___jp_1154_;
}
else
{
v___y_1155_ = v___y_1165_;
v___y_1156_ = v___x_1167_;
goto v___jp_1154_;
}
}
v___jp_1169_:
{
uint64_t v___x_1173_; uint64_t v___x_1174_; uint64_t v___x_1175_; uint64_t v___x_1176_;
v___x_1173_ = 1ULL;
v___x_1174_ = lean_uint64_lor(v___x_1173_, v___y_1170_);
v___x_1175_ = lean_uint64_lor(v___x_1174_, v___y_1171_);
v___x_1176_ = lean_uint64_lor(v___x_1175_, v___y_1172_);
return v___x_1176_;
}
v___jp_1177_:
{
uint64_t v___x_1180_; uint8_t v___x_1181_;
v___x_1180_ = 0ULL;
v___x_1181_ = lean_uint64_dec_eq(v___y_1179_, v___x_1180_);
if (v___x_1181_ == 0)
{
uint64_t v___x_1182_; uint64_t v___x_1183_; uint64_t v___x_1184_;
v___x_1182_ = lean_uint8_to_uint64(v_utilizationPct_1151_);
v___x_1183_ = 24ULL;
v___x_1184_ = lean_uint64_shift_left(v___x_1182_, v___x_1183_);
v___y_1170_ = v___y_1178_;
v___y_1171_ = v___y_1179_;
v___y_1172_ = v___x_1184_;
goto v___jp_1169_;
}
else
{
v___y_1170_ = v___y_1178_;
v___y_1171_ = v___y_1179_;
v___y_1172_ = v___x_1180_;
goto v___jp_1169_;
}
}
v___jp_1185_:
{
uint64_t v___x_1187_;
v___x_1187_ = 0ULL;
v___y_1178_ = v___y_1186_;
v___y_1179_ = v___x_1187_;
goto v___jp_1177_;
}
}
}

LEAN_EXPORT uint64_t orb_relative_time_bucket(uint64_t v_elapsedSecs_1252_){
_start:
{
uint64_t v___y_1254_; uint64_t v___x_1259_; uint8_t v___x_1260_;
v___x_1259_ = 45ULL;
v___x_1260_ = lean_uint64_dec_lt(v_elapsedSecs_1252_, v___x_1259_);
if (v___x_1260_ == 0)
{
uint64_t v___x_1261_; uint8_t v___x_1262_;
v___x_1261_ = 3600ULL;
v___x_1262_ = lean_uint64_dec_lt(v_elapsedSecs_1252_, v___x_1261_);
if (v___x_1262_ == 0)
{
uint64_t v___x_1263_; uint8_t v___x_1264_;
v___x_1263_ = 86400ULL;
v___x_1264_ = lean_uint64_dec_lt(v_elapsedSecs_1252_, v___x_1263_);
if (v___x_1264_ == 0)
{
uint64_t v___x_1265_; uint8_t v___x_1266_;
v___x_1265_ = 604800ULL;
v___x_1266_ = lean_uint64_dec_lt(v_elapsedSecs_1252_, v___x_1265_);
if (v___x_1266_ == 0)
{
uint64_t v_wks_1267_; uint64_t v___x_1268_; uint8_t v___x_1269_;
v_wks_1267_ = lean_uint64_div(v_elapsedSecs_1252_, v___x_1265_);
v___x_1268_ = 4294967295ULL;
v___x_1269_ = lean_uint64_dec_lt(v___x_1268_, v_wks_1267_);
if (v___x_1269_ == 0)
{
v___y_1254_ = v_wks_1267_;
goto v___jp_1253_;
}
else
{
v___y_1254_ = v___x_1268_;
goto v___jp_1253_;
}
}
else
{
uint64_t v___x_1270_; uint64_t v___x_1271_; uint64_t v___x_1272_; uint64_t v___x_1273_; uint64_t v___x_1274_;
v___x_1270_ = 3ULL;
v___x_1271_ = lean_uint64_div(v_elapsedSecs_1252_, v___x_1263_);
v___x_1272_ = 8ULL;
v___x_1273_ = lean_uint64_shift_left(v___x_1271_, v___x_1272_);
v___x_1274_ = lean_uint64_lor(v___x_1270_, v___x_1273_);
return v___x_1274_;
}
}
else
{
uint64_t v___x_1275_; uint64_t v___x_1276_; uint64_t v___x_1277_; uint64_t v___x_1278_; uint64_t v___x_1279_;
v___x_1275_ = 2ULL;
v___x_1276_ = lean_uint64_div(v_elapsedSecs_1252_, v___x_1261_);
v___x_1277_ = 8ULL;
v___x_1278_ = lean_uint64_shift_left(v___x_1276_, v___x_1277_);
v___x_1279_ = lean_uint64_lor(v___x_1275_, v___x_1278_);
return v___x_1279_;
}
}
else
{
uint64_t v___x_1280_; uint64_t v_mins_1281_; uint64_t v___x_1282_; uint64_t v___y_1284_; uint8_t v___x_1288_;
v___x_1280_ = 60ULL;
v_mins_1281_ = lean_uint64_div(v_elapsedSecs_1252_, v___x_1280_);
v___x_1282_ = 1ULL;
v___x_1288_ = lean_uint64_dec_le(v___x_1282_, v_mins_1281_);
if (v___x_1288_ == 0)
{
v___y_1284_ = v___x_1282_;
goto v___jp_1283_;
}
else
{
v___y_1284_ = v_mins_1281_;
goto v___jp_1283_;
}
v___jp_1283_:
{
uint64_t v___x_1285_; uint64_t v___x_1286_; uint64_t v___x_1287_;
v___x_1285_ = 8ULL;
v___x_1286_ = lean_uint64_shift_left(v___y_1284_, v___x_1285_);
v___x_1287_ = lean_uint64_lor(v___x_1282_, v___x_1286_);
return v___x_1287_;
}
}
}
else
{
uint64_t v___x_1289_;
v___x_1289_ = 0ULL;
return v___x_1289_;
}
v___jp_1253_:
{
uint64_t v___x_1255_; uint64_t v___x_1256_; uint64_t v___x_1257_; uint64_t v___x_1258_;
v___x_1255_ = 4ULL;
v___x_1256_ = 8ULL;
v___x_1257_ = lean_uint64_shift_left(v___y_1254_, v___x_1256_);
v___x_1258_ = lean_uint64_lor(v___x_1255_, v___x_1257_);
return v___x_1258_;
}
}
}

LEAN_EXPORT uint64_t orb_transcript_patch_step(uint32_t v_stateLen_1306_, uint32_t v_stateSeq_1307_, uint8_t v_eventKind_1308_, uint32_t v_deltaLen_1309_){
_start:
{
uint64_t v___y_1311_; uint32_t v___y_1312_; uint32_t v___y_1318_; uint8_t v___x_1325_; uint8_t v___x_1326_;
v___x_1325_ = 2;
v___x_1326_ = lean_uint8_dec_le(v_eventKind_1308_, v___x_1325_);
if (v___x_1326_ == 0)
{
uint64_t v___x_1327_; uint64_t v___x_1328_; uint64_t v___x_1329_; uint64_t v___x_1330_; uint64_t v___x_1331_;
v___x_1327_ = lean_uint32_to_uint64(v_stateLen_1306_);
v___x_1328_ = lean_uint32_to_uint64(v_stateSeq_1307_);
v___x_1329_ = 32ULL;
v___x_1330_ = lean_uint64_shift_left(v___x_1328_, v___x_1329_);
v___x_1331_ = lean_uint64_lor(v___x_1327_, v___x_1330_);
return v___x_1331_;
}
else
{
uint8_t v___x_1332_;
v___x_1332_ = lean_uint8_dec_eq(v_eventKind_1308_, v___x_1325_);
if (v___x_1332_ == 0)
{
uint8_t v___x_1333_; uint8_t v___x_1334_;
v___x_1333_ = 1;
v___x_1334_ = lean_uint8_dec_eq(v_eventKind_1308_, v___x_1333_);
if (v___x_1334_ == 0)
{
uint32_t v___x_1335_; uint32_t v___x_1336_; uint8_t v___x_1337_;
v___x_1335_ = 4294967295;
v___x_1336_ = lean_uint32_sub(v___x_1335_, v_deltaLen_1309_);
v___x_1337_ = lean_uint32_dec_le(v_stateLen_1306_, v___x_1336_);
if (v___x_1337_ == 0)
{
v___y_1318_ = v___x_1335_;
goto v___jp_1317_;
}
else
{
uint32_t v___x_1338_;
v___x_1338_ = lean_uint32_add(v_stateLen_1306_, v_deltaLen_1309_);
v___y_1318_ = v___x_1338_;
goto v___jp_1317_;
}
}
else
{
uint32_t v___x_1339_; uint8_t v___x_1340_;
v___x_1339_ = 0;
v___x_1340_ = lean_uint32_dec_lt(v___x_1339_, v_deltaLen_1309_);
if (v___x_1340_ == 0)
{
v___y_1318_ = v_stateLen_1306_;
goto v___jp_1317_;
}
else
{
v___y_1318_ = v_deltaLen_1309_;
goto v___jp_1317_;
}
}
}
else
{
uint32_t v___x_1341_;
v___x_1341_ = 0;
v___y_1318_ = v___x_1341_;
goto v___jp_1317_;
}
}
v___jp_1310_:
{
uint64_t v___x_1313_; uint64_t v___x_1314_; uint64_t v___x_1315_; uint64_t v___x_1316_;
v___x_1313_ = lean_uint32_to_uint64(v___y_1312_);
v___x_1314_ = 32ULL;
v___x_1315_ = lean_uint64_shift_left(v___x_1313_, v___x_1314_);
v___x_1316_ = lean_uint64_lor(v___y_1311_, v___x_1315_);
return v___x_1316_;
}
v___jp_1317_:
{
uint64_t v___x_1319_; uint32_t v___x_1320_; uint8_t v___x_1321_;
v___x_1319_ = lean_uint32_to_uint64(v___y_1318_);
v___x_1320_ = 4294967294;
v___x_1321_ = lean_uint32_dec_le(v_stateSeq_1307_, v___x_1320_);
if (v___x_1321_ == 0)
{
uint32_t v___x_1322_;
v___x_1322_ = 4294967295;
v___y_1311_ = v___x_1319_;
v___y_1312_ = v___x_1322_;
goto v___jp_1310_;
}
else
{
uint32_t v___x_1323_; uint32_t v___x_1324_;
v___x_1323_ = 1;
v___x_1324_ = lean_uint32_add(v_stateSeq_1307_, v___x_1323_);
v___y_1311_ = v___x_1319_;
v___y_1312_ = v___x_1324_;
goto v___jp_1310_;
}
}
}
}

LEAN_EXPORT uint32_t orb_attribution_step(uint8_t v_principalKind_1463_, uint8_t v_claimedKind_1464_, uint8_t v_sameMission_1465_, uint8_t v_isDescendant_1466_){
_start:
{
uint8_t v___y_1468_; uint8_t v___y_1473_; uint8_t v___y_1477_; uint8_t v___y_1478_; uint8_t v___y_1481_; uint8_t v___x_1516_; uint8_t v___x_1517_;
v___x_1516_ = 6;
v___x_1517_ = lean_uint8_dec_le(v_principalKind_1463_, v___x_1516_);
if (v___x_1517_ == 0)
{
uint8_t v___x_1518_;
v___x_1518_ = 0;
v___y_1481_ = v___x_1518_;
goto v___jp_1480_;
}
else
{
v___y_1481_ = v_principalKind_1463_;
goto v___jp_1480_;
}
v___jp_1467_:
{
uint32_t v___x_1469_; uint32_t v___x_1470_; uint32_t v___x_1471_;
v___x_1469_ = lean_uint8_to_uint32(v___y_1468_);
v___x_1470_ = 256;
v___x_1471_ = lean_uint32_lor(v___x_1469_, v___x_1470_);
return v___x_1471_;
}
v___jp_1472_:
{
uint8_t v___x_1474_; uint8_t v___x_1475_;
v___x_1474_ = 0;
v___x_1475_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1474_);
if (v___x_1475_ == 0)
{
v___y_1468_ = v_claimedKind_1464_;
goto v___jp_1467_;
}
else
{
v___y_1468_ = v___y_1473_;
goto v___jp_1467_;
}
}
v___jp_1476_:
{
if (v___y_1478_ == 0)
{
uint32_t v___x_1479_;
v___x_1479_ = lean_uint8_to_uint32(v___y_1477_);
return v___x_1479_;
}
else
{
v___y_1473_ = v___y_1477_;
goto v___jp_1472_;
}
}
v___jp_1480_:
{
uint8_t v___x_1482_; uint8_t v___x_1483_;
v___x_1482_ = 0;
v___x_1483_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1482_);
if (v___x_1483_ == 0)
{
uint8_t v___x_1484_; uint8_t v___x_1485_;
v___x_1484_ = 5;
v___x_1485_ = lean_uint8_dec_eq(v___y_1481_, v___x_1484_);
if (v___x_1485_ == 0)
{
uint8_t v___x_1486_; uint8_t v___x_1487_;
v___x_1486_ = 1;
v___x_1487_ = lean_uint8_dec_eq(v___y_1481_, v___x_1486_);
if (v___x_1487_ == 0)
{
uint8_t v___x_1488_; uint8_t v___x_1489_;
v___x_1488_ = 2;
v___x_1489_ = lean_uint8_dec_eq(v___y_1481_, v___x_1488_);
if (v___x_1489_ == 0)
{
uint8_t v___x_1490_; uint8_t v___x_1491_;
v___x_1490_ = 3;
v___x_1491_ = lean_uint8_dec_eq(v___y_1481_, v___x_1490_);
if (v___x_1491_ == 0)
{
uint8_t v___x_1492_; uint8_t v___x_1493_;
v___x_1492_ = 4;
v___x_1493_ = lean_uint8_dec_eq(v___y_1481_, v___x_1492_);
if (v___x_1493_ == 0)
{
uint8_t v___x_1494_; uint8_t v___x_1495_;
v___x_1494_ = 6;
v___x_1495_ = lean_uint8_dec_eq(v___y_1481_, v___x_1494_);
if (v___x_1495_ == 0)
{
uint32_t v___x_1496_;
v___x_1496_ = lean_uint8_to_uint32(v___y_1481_);
return v___x_1496_;
}
else
{
uint8_t v___x_1497_;
v___x_1497_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1494_);
v___y_1477_ = v___y_1481_;
v___y_1478_ = v___x_1497_;
goto v___jp_1476_;
}
}
else
{
uint8_t v___x_1498_;
v___x_1498_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1492_);
v___y_1477_ = v___y_1481_;
v___y_1478_ = v___x_1498_;
goto v___jp_1476_;
}
}
else
{
uint8_t v___x_1499_;
v___x_1499_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1490_);
v___y_1477_ = v___y_1481_;
v___y_1478_ = v___x_1499_;
goto v___jp_1476_;
}
}
else
{
uint8_t v___x_1500_;
v___x_1500_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1486_);
if (v___x_1500_ == 0)
{
uint8_t v___x_1501_;
v___x_1501_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1488_);
if (v___x_1501_ == 0)
{
uint32_t v___x_1502_;
v___x_1502_ = lean_uint8_to_uint32(v___y_1481_);
return v___x_1502_;
}
else
{
uint8_t v___x_1503_;
v___x_1503_ = lean_uint8_dec_eq(v_isDescendant_1466_, v___x_1486_);
v___y_1477_ = v___y_1481_;
v___y_1478_ = v___x_1503_;
goto v___jp_1476_;
}
}
else
{
uint8_t v___x_1504_;
v___x_1504_ = lean_uint8_dec_eq(v_sameMission_1465_, v___x_1486_);
v___y_1477_ = v___y_1481_;
v___y_1478_ = v___x_1504_;
goto v___jp_1476_;
}
}
}
else
{
uint8_t v___x_1505_;
v___x_1505_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1486_);
if (v___x_1505_ == 0)
{
uint8_t v___x_1506_; uint8_t v___x_1507_;
v___x_1506_ = 2;
v___x_1507_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1506_);
if (v___x_1507_ == 0)
{
uint32_t v___x_1508_;
v___x_1508_ = lean_uint8_to_uint32(v___y_1481_);
return v___x_1508_;
}
else
{
uint8_t v___x_1509_;
v___x_1509_ = lean_uint8_dec_eq(v_isDescendant_1466_, v___x_1486_);
v___y_1477_ = v___y_1481_;
v___y_1478_ = v___x_1509_;
goto v___jp_1476_;
}
}
else
{
uint8_t v___x_1510_;
v___x_1510_ = lean_uint8_dec_eq(v_sameMission_1465_, v___x_1486_);
v___y_1477_ = v___y_1481_;
v___y_1478_ = v___x_1510_;
goto v___jp_1476_;
}
}
}
else
{
uint8_t v___x_1511_; uint8_t v___x_1512_;
v___x_1511_ = 1;
v___x_1512_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1511_);
if (v___x_1512_ == 0)
{
uint8_t v___x_1513_; uint8_t v___x_1514_;
v___x_1513_ = 2;
v___x_1514_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1513_);
if (v___x_1514_ == 0)
{
uint8_t v___x_1515_;
v___x_1515_ = lean_uint8_dec_eq(v_claimedKind_1464_, v___x_1484_);
v___y_1477_ = v___y_1481_;
v___y_1478_ = v___x_1515_;
goto v___jp_1476_;
}
else
{
v___y_1473_ = v___y_1481_;
goto v___jp_1472_;
}
}
else
{
v___y_1473_ = v___y_1481_;
goto v___jp_1472_;
}
}
}
else
{
v___y_1473_ = v___y_1481_;
goto v___jp_1472_;
}
}
}
}

LEAN_EXPORT uint8_t orb_schedule_step(uint8_t v_op_1588_, uint8_t v_known_1589_, uint8_t v_cancelled_1590_, uint8_t v_ownerTerminal_1591_, uint8_t v_authorized_1592_, uint8_t v_busy_1593_, uint64_t v_lastFired_1594_, uint64_t v_nextDue_1595_, uint64_t v_now_1596_){
_start:
{
uint8_t v___x_1597_; uint8_t v___x_1598_;
v___x_1597_ = 1;
v___x_1598_ = lean_uint8_dec_eq(v_authorized_1592_, v___x_1597_);
if (v___x_1598_ == 0)
{
uint8_t v___x_1599_;
v___x_1599_ = 0;
return v___x_1599_;
}
else
{
uint8_t v___x_1600_; uint8_t v___x_1601_;
v___x_1600_ = 0;
v___x_1601_ = lean_uint8_dec_eq(v_op_1588_, v___x_1600_);
if (v___x_1601_ == 0)
{
uint8_t v___x_1602_;
v___x_1602_ = lean_uint8_dec_eq(v_cancelled_1590_, v___x_1597_);
if (v___x_1602_ == 0)
{
uint8_t v___x_1603_;
v___x_1603_ = lean_uint8_dec_eq(v_ownerTerminal_1591_, v___x_1597_);
if (v___x_1603_ == 0)
{
uint8_t v___x_1604_;
v___x_1604_ = lean_uint64_dec_lt(v_lastFired_1594_, v_nextDue_1595_);
if (v___x_1604_ == 0)
{
uint8_t v___x_1605_;
v___x_1605_ = 4;
return v___x_1605_;
}
else
{
uint8_t v___x_1606_;
v___x_1606_ = lean_uint64_dec_le(v_nextDue_1595_, v_now_1596_);
if (v___x_1606_ == 0)
{
uint8_t v___x_1607_;
v___x_1607_ = 4;
return v___x_1607_;
}
else
{
uint8_t v___x_1608_;
v___x_1608_ = lean_uint8_dec_eq(v_busy_1593_, v___x_1597_);
if (v___x_1608_ == 0)
{
uint8_t v___x_1609_;
v___x_1609_ = 3;
return v___x_1609_;
}
else
{
uint8_t v___x_1610_;
v___x_1610_ = 4;
return v___x_1610_;
}
}
}
}
else
{
return v___x_1600_;
}
}
else
{
return v___x_1600_;
}
}
else
{
uint8_t v___x_1611_;
v___x_1611_ = lean_uint8_dec_eq(v_known_1589_, v___x_1597_);
if (v___x_1611_ == 0)
{
uint8_t v___x_1612_;
v___x_1612_ = lean_uint8_dec_eq(v_ownerTerminal_1591_, v___x_1597_);
if (v___x_1612_ == 0)
{
return v___x_1597_;
}
else
{
return v___x_1600_;
}
}
else
{
uint8_t v___x_1613_;
v___x_1613_ = 2;
return v___x_1613_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_stats_settle_step(uint64_t v_acc_1651_, uint64_t v_cost_1652_, uint8_t v_seen_1653_){
_start:
{
uint8_t v___x_1654_; uint8_t v___x_1655_;
v___x_1654_ = 1;
v___x_1655_ = lean_uint8_dec_eq(v_seen_1653_, v___x_1654_);
if (v___x_1655_ == 0)
{
uint64_t v___x_1656_; uint64_t v___x_1657_; uint8_t v___x_1658_;
v___x_1656_ = 18446744073709551615ULL;
v___x_1657_ = lean_uint64_sub(v___x_1656_, v_cost_1652_);
v___x_1658_ = lean_uint64_dec_le(v_acc_1651_, v___x_1657_);
if (v___x_1658_ == 0)
{
return v___x_1656_;
}
else
{
uint64_t v___x_1659_;
v___x_1659_ = lean_uint64_add(v_acc_1651_, v_cost_1652_);
return v___x_1659_;
}
}
else
{
return v_acc_1651_;
}
}
}

LEAN_EXPORT uint32_t orb_privilege_step(uint8_t v_sameOwner_1668_, uint8_t v_missionActive_1669_, uint8_t v_biometricSigned_1670_, uint8_t v_scopeRank_1671_, uint8_t v_maxGrantedScope_1672_, uint8_t v_bunkerState_1673_, uint8_t v_revoked_1674_, uint64_t v_nowEpoch_1675_, uint64_t v_grantExpiresAt_1676_, uint64_t v_sessionExpiresAt_1677_){
_start:
{
uint8_t v___x_1678_; uint8_t v___x_1679_;
v___x_1678_ = 0;
v___x_1679_ = lean_uint8_dec_eq(v_missionActive_1669_, v___x_1678_);
if (v___x_1679_ == 0)
{
uint8_t v___x_1680_; uint8_t v___x_1681_;
v___x_1680_ = 1;
v___x_1681_ = lean_uint8_dec_eq(v_revoked_1674_, v___x_1680_);
if (v___x_1681_ == 0)
{
uint8_t v___x_1682_;
v___x_1682_ = lean_uint8_dec_eq(v_bunkerState_1673_, v___x_1678_);
if (v___x_1682_ == 0)
{
uint32_t v___x_1683_;
v___x_1683_ = 65536;
return v___x_1683_;
}
else
{
uint8_t v___x_1684_;
v___x_1684_ = lean_uint64_dec_le(v_grantExpiresAt_1676_, v_nowEpoch_1675_);
if (v___x_1684_ == 0)
{
uint8_t v___x_1685_;
v___x_1685_ = lean_uint64_dec_le(v_sessionExpiresAt_1677_, v_nowEpoch_1675_);
if (v___x_1685_ == 0)
{
uint8_t v___x_1686_;
v___x_1686_ = lean_uint8_dec_eq(v_sameOwner_1668_, v___x_1680_);
if (v___x_1686_ == 0)
{
uint32_t v___x_1687_;
v___x_1687_ = 0;
return v___x_1687_;
}
else
{
uint8_t v___x_1688_;
v___x_1688_ = lean_uint8_dec_eq(v_biometricSigned_1670_, v___x_1680_);
if (v___x_1688_ == 0)
{
uint32_t v___x_1689_;
v___x_1689_ = 0;
return v___x_1689_;
}
else
{
uint8_t v___x_1690_;
v___x_1690_ = lean_uint8_dec_le(v_scopeRank_1671_, v_maxGrantedScope_1672_);
if (v___x_1690_ == 0)
{
uint32_t v___x_1691_;
v___x_1691_ = 0;
return v___x_1691_;
}
else
{
uint8_t v___x_1692_; uint8_t v___x_1693_;
v___x_1692_ = 2;
v___x_1693_ = lean_uint8_dec_lt(v_scopeRank_1671_, v___x_1692_);
if (v___x_1693_ == 0)
{
uint32_t v___x_1694_;
v___x_1694_ = 1;
return v___x_1694_;
}
else
{
uint32_t v___x_1695_;
v___x_1695_ = 257;
return v___x_1695_;
}
}
}
}
}
else
{
uint32_t v___x_1696_;
v___x_1696_ = 65536;
return v___x_1696_;
}
}
else
{
uint32_t v___x_1697_;
v___x_1697_ = 65536;
return v___x_1697_;
}
}
}
else
{
uint32_t v___x_1698_;
v___x_1698_ = 65536;
return v___x_1698_;
}
}
else
{
uint32_t v___x_1699_;
v___x_1699_ = 65536;
return v___x_1699_;
}
}
}

LEAN_EXPORT uint32_t orb_bunker_step(uint8_t v_currentState_1722_, uint8_t v_canaryTripped_1723_, uint8_t v_authFailureBurst_1724_, uint8_t v_manualTrigger_1725_, uint8_t v_biometricUnbunker_1726_){
_start:
{
uint8_t v___x_1727_; uint8_t v___y_1729_; uint32_t v___y_1730_; uint32_t v___y_1731_; uint8_t v___y_1737_; uint8_t v___y_1738_; uint8_t v___y_1744_; uint8_t v___x_1757_;
v___x_1727_ = 2;
v___x_1757_ = lean_uint8_dec_le(v_currentState_1722_, v___x_1727_);
if (v___x_1757_ == 0)
{
v___y_1744_ = v___x_1727_;
goto v___jp_1743_;
}
else
{
v___y_1744_ = v_currentState_1722_;
goto v___jp_1743_;
}
v___jp_1728_:
{
uint32_t v___x_1732_; uint8_t v___x_1733_;
v___x_1732_ = lean_uint32_lor(v___y_1730_, v___y_1731_);
v___x_1733_ = lean_uint8_dec_eq(v___y_1729_, v___x_1727_);
if (v___x_1733_ == 0)
{
return v___x_1732_;
}
else
{
uint32_t v___x_1734_; uint32_t v___x_1735_;
v___x_1734_ = 65536;
v___x_1735_ = lean_uint32_lor(v___x_1732_, v___x_1734_);
return v___x_1735_;
}
}
v___jp_1736_:
{
uint32_t v___x_1739_; uint8_t v___x_1740_;
v___x_1739_ = lean_uint8_to_uint32(v___y_1738_);
v___x_1740_ = lean_uint8_dec_le(v___y_1737_, v___y_1738_);
if (v___x_1740_ == 0)
{
uint32_t v___x_1741_;
v___x_1741_ = 0;
v___y_1729_ = v___y_1738_;
v___y_1730_ = v___x_1739_;
v___y_1731_ = v___x_1741_;
goto v___jp_1728_;
}
else
{
uint32_t v___x_1742_;
v___x_1742_ = 256;
v___y_1729_ = v___y_1738_;
v___y_1730_ = v___x_1739_;
v___y_1731_ = v___x_1742_;
goto v___jp_1728_;
}
}
v___jp_1743_:
{
uint8_t v___x_1745_; uint8_t v___x_1746_;
v___x_1745_ = 1;
v___x_1746_ = lean_uint8_dec_eq(v_canaryTripped_1723_, v___x_1745_);
if (v___x_1746_ == 0)
{
uint8_t v___x_1747_;
v___x_1747_ = lean_uint8_dec_eq(v_manualTrigger_1725_, v___x_1727_);
if (v___x_1747_ == 0)
{
uint8_t v___x_1748_;
v___x_1748_ = lean_uint8_dec_eq(v___y_1744_, v___x_1727_);
if (v___x_1748_ == 0)
{
uint8_t v___x_1749_;
v___x_1749_ = lean_uint8_dec_eq(v_authFailureBurst_1724_, v___x_1745_);
if (v___x_1749_ == 0)
{
uint8_t v___x_1750_;
v___x_1750_ = lean_uint8_dec_eq(v_manualTrigger_1725_, v___x_1745_);
if (v___x_1750_ == 0)
{
uint8_t v___x_1751_;
v___x_1751_ = lean_uint8_dec_eq(v___y_1744_, v___x_1745_);
if (v___x_1751_ == 0)
{
uint8_t v___x_1752_;
v___x_1752_ = 0;
v___y_1737_ = v___x_1745_;
v___y_1738_ = v___x_1752_;
goto v___jp_1736_;
}
else
{
uint8_t v___x_1753_;
v___x_1753_ = lean_uint8_dec_eq(v_biometricUnbunker_1726_, v___x_1745_);
if (v___x_1753_ == 0)
{
v___y_1737_ = v___x_1745_;
v___y_1738_ = v___x_1745_;
goto v___jp_1736_;
}
else
{
uint8_t v___x_1754_;
v___x_1754_ = 0;
v___y_1737_ = v___x_1745_;
v___y_1738_ = v___x_1754_;
goto v___jp_1736_;
}
}
}
else
{
v___y_1737_ = v___x_1745_;
v___y_1738_ = v___x_1745_;
goto v___jp_1736_;
}
}
else
{
v___y_1737_ = v___x_1745_;
v___y_1738_ = v___x_1745_;
goto v___jp_1736_;
}
}
else
{
uint8_t v___x_1755_;
v___x_1755_ = lean_uint8_dec_eq(v_biometricUnbunker_1726_, v___x_1745_);
if (v___x_1755_ == 0)
{
v___y_1737_ = v___x_1745_;
v___y_1738_ = v___x_1727_;
goto v___jp_1736_;
}
else
{
uint8_t v___x_1756_;
v___x_1756_ = 0;
v___y_1737_ = v___x_1745_;
v___y_1738_ = v___x_1756_;
goto v___jp_1736_;
}
}
}
else
{
v___y_1737_ = v___x_1745_;
v___y_1738_ = v___x_1727_;
goto v___jp_1736_;
}
}
else
{
v___y_1737_ = v___x_1745_;
v___y_1738_ = v___x_1727_;
goto v___jp_1736_;
}
}
}
}

LEAN_EXPORT uint8_t orb_deploy_gate_step(uint8_t v_isProdService_1770_, uint8_t v_serviceMatches_1771_, uint8_t v_callingOnSelf_1772_, uint8_t v_debounceOk_1773_, uint8_t v_forceFlag_1774_, uint8_t v_biometricApproved_1775_, uint8_t v_bunkerState_1776_, uint32_t v_liveWriters_1777_){
_start:
{
uint8_t v___x_1778_; uint8_t v___y_1780_; uint8_t v___x_1789_;
v___x_1778_ = 1;
v___x_1789_ = lean_uint8_dec_eq(v_serviceMatches_1771_, v___x_1778_);
if (v___x_1789_ == 0)
{
v___y_1780_ = v___x_1789_;
goto v___jp_1779_;
}
else
{
uint8_t v___x_1790_; uint8_t v___x_1791_;
v___x_1790_ = 0;
v___x_1791_ = lean_uint8_dec_eq(v_callingOnSelf_1772_, v___x_1790_);
if (v___x_1791_ == 0)
{
v___y_1780_ = v___x_1791_;
goto v___jp_1779_;
}
else
{
uint8_t v___x_1792_;
v___x_1792_ = lean_uint8_dec_eq(v_debounceOk_1773_, v___x_1778_);
if (v___x_1792_ == 0)
{
v___y_1780_ = v___x_1792_;
goto v___jp_1779_;
}
else
{
uint32_t v___x_1793_; uint8_t v___x_1794_;
v___x_1793_ = 0;
v___x_1794_ = lean_uint32_dec_eq(v_liveWriters_1777_, v___x_1793_);
if (v___x_1794_ == 0)
{
uint8_t v___x_1795_;
v___x_1795_ = lean_uint8_dec_eq(v_forceFlag_1774_, v___x_1778_);
if (v___x_1795_ == 0)
{
v___y_1780_ = v___x_1795_;
goto v___jp_1779_;
}
else
{
goto v___jp_1786_;
}
}
else
{
goto v___jp_1786_;
}
}
}
}
v___jp_1779_:
{
uint8_t v___x_1781_;
v___x_1781_ = lean_uint8_dec_eq(v_isProdService_1770_, v___x_1778_);
if (v___x_1781_ == 0)
{
if (v___y_1780_ == 0)
{
uint8_t v___x_1782_;
v___x_1782_ = 0;
return v___x_1782_;
}
else
{
return v___x_1778_;
}
}
else
{
if (v___y_1780_ == 0)
{
uint8_t v___x_1783_;
v___x_1783_ = 0;
return v___x_1783_;
}
else
{
uint8_t v___x_1784_;
v___x_1784_ = lean_uint8_dec_eq(v_biometricApproved_1775_, v___x_1778_);
if (v___x_1784_ == 0)
{
uint8_t v___x_1785_;
v___x_1785_ = 0;
return v___x_1785_;
}
else
{
return v___x_1778_;
}
}
}
}
v___jp_1786_:
{
uint8_t v___x_1787_; uint8_t v___x_1788_;
v___x_1787_ = 0;
v___x_1788_ = lean_uint8_dec_eq(v_bunkerState_1776_, v___x_1787_);
v___y_1780_ = v___x_1788_;
goto v___jp_1779_;
}
}
}

LEAN_EXPORT uint64_t orb_scroll_max_top(uint64_t v_content_1814_, uint64_t v_viewport_1815_){
_start:
{
uint8_t v___x_1816_;
v___x_1816_ = lean_uint64_dec_le(v_viewport_1815_, v_content_1814_);
if (v___x_1816_ == 0)
{
uint64_t v___x_1817_;
v___x_1817_ = 0ULL;
return v___x_1817_;
}
else
{
uint64_t v___x_1818_;
v___x_1818_ = lean_uint64_sub(v_content_1814_, v_viewport_1815_);
return v___x_1818_;
}
}
}

LEAN_EXPORT uint64_t orb_scroll_clamp_top(uint64_t v_content_1825_, uint64_t v_viewport_1826_, uint64_t v_top_1827_){
_start:
{
uint64_t v___y_1829_; uint8_t v___x_1831_;
v___x_1831_ = lean_uint64_dec_le(v_viewport_1826_, v_content_1825_);
if (v___x_1831_ == 0)
{
uint64_t v___x_1832_;
v___x_1832_ = 0ULL;
v___y_1829_ = v___x_1832_;
goto v___jp_1828_;
}
else
{
uint64_t v___x_1833_;
v___x_1833_ = lean_uint64_sub(v_content_1825_, v_viewport_1826_);
v___y_1829_ = v___x_1833_;
goto v___jp_1828_;
}
v___jp_1828_:
{
uint8_t v___x_1830_;
v___x_1830_ = lean_uint64_dec_le(v_top_1827_, v___y_1829_);
if (v___x_1830_ == 0)
{
return v___y_1829_;
}
else
{
return v_top_1827_;
}
}
}
}

LEAN_EXPORT uint64_t orb_scroll_gap(uint64_t v_content_1842_, uint64_t v_viewport_1843_, uint64_t v_top_1844_){
_start:
{
uint64_t v___y_1846_; uint64_t v___y_1847_; uint64_t v___y_1852_; uint64_t v___y_1853_; uint64_t v___y_1856_; uint8_t v___x_1860_;
v___x_1860_ = lean_uint64_dec_le(v_viewport_1843_, v_content_1842_);
if (v___x_1860_ == 0)
{
uint64_t v___x_1861_;
v___x_1861_ = 0ULL;
v___y_1856_ = v___x_1861_;
goto v___jp_1855_;
}
else
{
uint64_t v___x_1862_;
v___x_1862_ = lean_uint64_sub(v_content_1842_, v_viewport_1843_);
v___y_1856_ = v___x_1862_;
goto v___jp_1855_;
}
v___jp_1845_:
{
uint8_t v___x_1848_;
v___x_1848_ = lean_uint64_dec_le(v___y_1847_, v___y_1846_);
if (v___x_1848_ == 0)
{
uint64_t v___x_1849_;
v___x_1849_ = 0ULL;
return v___x_1849_;
}
else
{
uint64_t v___x_1850_;
v___x_1850_ = lean_uint64_sub(v___y_1846_, v___y_1847_);
return v___x_1850_;
}
}
v___jp_1851_:
{
uint8_t v___x_1854_;
v___x_1854_ = lean_uint64_dec_le(v_top_1844_, v___y_1853_);
if (v___x_1854_ == 0)
{
v___y_1846_ = v___y_1852_;
v___y_1847_ = v___y_1853_;
goto v___jp_1845_;
}
else
{
v___y_1846_ = v___y_1852_;
v___y_1847_ = v_top_1844_;
goto v___jp_1845_;
}
}
v___jp_1855_:
{
uint8_t v___x_1857_;
v___x_1857_ = lean_uint64_dec_le(v_viewport_1843_, v_content_1842_);
if (v___x_1857_ == 0)
{
uint64_t v___x_1858_;
v___x_1858_ = 0ULL;
v___y_1852_ = v___y_1856_;
v___y_1853_ = v___x_1858_;
goto v___jp_1851_;
}
else
{
uint64_t v___x_1859_;
v___x_1859_ = lean_uint64_sub(v_content_1842_, v_viewport_1843_);
v___y_1852_ = v___y_1856_;
v___y_1853_ = v___x_1859_;
goto v___jp_1851_;
}
}
}
}

LEAN_EXPORT uint64_t orb_scroll_layout_step(uint8_t v_pinned_1871_, uint64_t v_content_1872_, uint64_t v_viewport_1873_, uint64_t v_top_1874_){
_start:
{
uint64_t v___y_1876_; uint8_t v___x_1878_; uint8_t v___x_1879_;
v___x_1878_ = 1;
v___x_1879_ = lean_uint8_dec_eq(v_pinned_1871_, v___x_1878_);
if (v___x_1879_ == 0)
{
uint8_t v___x_1880_;
v___x_1880_ = lean_uint64_dec_le(v_viewport_1873_, v_content_1872_);
if (v___x_1880_ == 0)
{
uint64_t v___x_1881_;
v___x_1881_ = 0ULL;
v___y_1876_ = v___x_1881_;
goto v___jp_1875_;
}
else
{
uint64_t v___x_1882_;
v___x_1882_ = lean_uint64_sub(v_content_1872_, v_viewport_1873_);
v___y_1876_ = v___x_1882_;
goto v___jp_1875_;
}
}
else
{
uint8_t v___x_1883_;
v___x_1883_ = lean_uint64_dec_le(v_viewport_1873_, v_content_1872_);
if (v___x_1883_ == 0)
{
uint64_t v___x_1884_;
v___x_1884_ = 0ULL;
return v___x_1884_;
}
else
{
uint64_t v___x_1885_;
v___x_1885_ = lean_uint64_sub(v_content_1872_, v_viewport_1873_);
return v___x_1885_;
}
}
v___jp_1875_:
{
uint8_t v___x_1877_;
v___x_1877_ = lean_uint64_dec_le(v_top_1874_, v___y_1876_);
if (v___x_1877_ == 0)
{
return v___y_1876_;
}
else
{
return v_top_1874_;
}
}
}
}

LEAN_EXPORT uint8_t orb_scroll_user_step(uint64_t v_content_1896_, uint64_t v_viewport_1897_, uint64_t v_top_1898_, uint64_t v_threshold_1899_){
_start:
{
uint64_t v___y_1901_; uint64_t v___y_1906_; uint64_t v___y_1907_; uint64_t v___y_1912_; uint64_t v___y_1913_; uint64_t v___y_1916_; uint8_t v___x_1920_;
v___x_1920_ = lean_uint64_dec_le(v_viewport_1897_, v_content_1896_);
if (v___x_1920_ == 0)
{
uint64_t v___x_1921_;
v___x_1921_ = 0ULL;
v___y_1916_ = v___x_1921_;
goto v___jp_1915_;
}
else
{
uint64_t v___x_1922_;
v___x_1922_ = lean_uint64_sub(v_content_1896_, v_viewport_1897_);
v___y_1916_ = v___x_1922_;
goto v___jp_1915_;
}
v___jp_1900_:
{
uint8_t v___x_1902_;
v___x_1902_ = lean_uint64_dec_le(v___y_1901_, v_threshold_1899_);
if (v___x_1902_ == 0)
{
uint8_t v___x_1903_;
v___x_1903_ = 0;
return v___x_1903_;
}
else
{
uint8_t v___x_1904_;
v___x_1904_ = 1;
return v___x_1904_;
}
}
v___jp_1905_:
{
uint8_t v___x_1908_;
v___x_1908_ = lean_uint64_dec_le(v___y_1907_, v___y_1906_);
if (v___x_1908_ == 0)
{
uint64_t v___x_1909_;
v___x_1909_ = 0ULL;
v___y_1901_ = v___x_1909_;
goto v___jp_1900_;
}
else
{
uint64_t v___x_1910_;
v___x_1910_ = lean_uint64_sub(v___y_1906_, v___y_1907_);
v___y_1901_ = v___x_1910_;
goto v___jp_1900_;
}
}
v___jp_1911_:
{
uint8_t v___x_1914_;
v___x_1914_ = lean_uint64_dec_le(v_top_1898_, v___y_1913_);
if (v___x_1914_ == 0)
{
v___y_1906_ = v___y_1912_;
v___y_1907_ = v___y_1913_;
goto v___jp_1905_;
}
else
{
v___y_1906_ = v___y_1912_;
v___y_1907_ = v_top_1898_;
goto v___jp_1905_;
}
}
v___jp_1915_:
{
uint8_t v___x_1917_;
v___x_1917_ = lean_uint64_dec_le(v_viewport_1897_, v_content_1896_);
if (v___x_1917_ == 0)
{
uint64_t v___x_1918_;
v___x_1918_ = 0ULL;
v___y_1912_ = v___y_1916_;
v___y_1913_ = v___x_1918_;
goto v___jp_1911_;
}
else
{
uint64_t v___x_1919_;
v___x_1919_ = lean_uint64_sub(v_content_1896_, v_viewport_1897_);
v___y_1912_ = v___y_1916_;
v___y_1913_ = v___x_1919_;
goto v___jp_1911_;
}
}
}
}

LEAN_EXPORT uint64_t orb_scroll_jump_step(uint64_t v_content_1933_, uint64_t v_viewport_1934_){
_start:
{
uint8_t v___x_1935_;
v___x_1935_ = lean_uint64_dec_le(v_viewport_1934_, v_content_1933_);
if (v___x_1935_ == 0)
{
uint64_t v___x_1936_;
v___x_1936_ = 0ULL;
return v___x_1936_;
}
else
{
uint64_t v___x_1937_;
v___x_1937_ = lean_uint64_sub(v_content_1933_, v_viewport_1934_);
return v___x_1937_;
}
}
}

LEAN_EXPORT uint64_t orb_scroll_correct(uint8_t v_pinned_1944_, uint64_t v_content_1945_, uint64_t v_viewport_1946_, uint64_t v_top_1947_){
_start:
{
uint64_t v___y_1949_; uint8_t v___x_1951_; uint8_t v___x_1952_;
v___x_1951_ = 1;
v___x_1952_ = lean_uint8_dec_eq(v_pinned_1944_, v___x_1951_);
if (v___x_1952_ == 0)
{
uint8_t v___x_1953_;
v___x_1953_ = lean_uint64_dec_le(v_viewport_1946_, v_content_1945_);
if (v___x_1953_ == 0)
{
uint64_t v___x_1954_;
v___x_1954_ = 0ULL;
v___y_1949_ = v___x_1954_;
goto v___jp_1948_;
}
else
{
uint64_t v___x_1955_;
v___x_1955_ = lean_uint64_sub(v_content_1945_, v_viewport_1946_);
v___y_1949_ = v___x_1955_;
goto v___jp_1948_;
}
}
else
{
uint8_t v___x_1956_;
v___x_1956_ = lean_uint64_dec_le(v_viewport_1946_, v_content_1945_);
if (v___x_1956_ == 0)
{
uint64_t v___x_1957_;
v___x_1957_ = 0ULL;
return v___x_1957_;
}
else
{
uint64_t v___x_1958_;
v___x_1958_ = lean_uint64_sub(v_content_1945_, v_viewport_1946_);
return v___x_1958_;
}
}
v___jp_1948_:
{
uint8_t v___x_1950_;
v___x_1950_ = lean_uint64_dec_le(v_top_1947_, v___y_1949_);
if (v___x_1950_ == 0)
{
return v___y_1949_;
}
else
{
return v_top_1947_;
}
}
}
}

LEAN_EXPORT uint8_t orb_scroll_shows_jump(uint8_t v_pinned_1969_, uint64_t v_content_1970_, uint64_t v_viewport_1971_, uint64_t v_top_1972_, uint64_t v_pillThreshold_1973_){
_start:
{
uint8_t v___x_1974_; uint64_t v___y_1976_; uint64_t v___y_1980_; uint64_t v___y_1981_; uint64_t v___y_1986_; uint64_t v___y_1987_; uint64_t v___y_1990_; uint8_t v___x_1994_;
v___x_1974_ = 0;
v___x_1994_ = lean_uint8_dec_eq(v_pinned_1969_, v___x_1974_);
if (v___x_1994_ == 0)
{
return v___x_1974_;
}
else
{
uint64_t v___x_1995_; uint8_t v___x_1996_;
v___x_1995_ = 18446744073709551591ULL;
v___x_1996_ = lean_uint64_dec_le(v_viewport_1971_, v___x_1995_);
if (v___x_1996_ == 0)
{
return v___x_1974_;
}
else
{
uint64_t v___x_1997_; uint64_t v___x_1998_; uint8_t v___x_1999_;
v___x_1997_ = 24ULL;
v___x_1998_ = lean_uint64_add(v_viewport_1971_, v___x_1997_);
v___x_1999_ = lean_uint64_dec_lt(v___x_1998_, v_content_1970_);
if (v___x_1999_ == 0)
{
return v___x_1974_;
}
else
{
uint8_t v___x_2000_;
v___x_2000_ = lean_uint64_dec_le(v_viewport_1971_, v_content_1970_);
if (v___x_2000_ == 0)
{
uint64_t v___x_2001_;
v___x_2001_ = 0ULL;
v___y_1990_ = v___x_2001_;
goto v___jp_1989_;
}
else
{
uint64_t v___x_2002_;
v___x_2002_ = lean_uint64_sub(v_content_1970_, v_viewport_1971_);
v___y_1990_ = v___x_2002_;
goto v___jp_1989_;
}
}
}
}
v___jp_1975_:
{
uint8_t v___x_1977_;
v___x_1977_ = lean_uint64_dec_lt(v_pillThreshold_1973_, v___y_1976_);
if (v___x_1977_ == 0)
{
return v___x_1974_;
}
else
{
uint8_t v___x_1978_;
v___x_1978_ = 1;
return v___x_1978_;
}
}
v___jp_1979_:
{
uint8_t v___x_1982_;
v___x_1982_ = lean_uint64_dec_le(v___y_1981_, v___y_1980_);
if (v___x_1982_ == 0)
{
uint64_t v___x_1983_;
v___x_1983_ = 0ULL;
v___y_1976_ = v___x_1983_;
goto v___jp_1975_;
}
else
{
uint64_t v___x_1984_;
v___x_1984_ = lean_uint64_sub(v___y_1980_, v___y_1981_);
v___y_1976_ = v___x_1984_;
goto v___jp_1975_;
}
}
v___jp_1985_:
{
uint8_t v___x_1988_;
v___x_1988_ = lean_uint64_dec_le(v_top_1972_, v___y_1987_);
if (v___x_1988_ == 0)
{
v___y_1980_ = v___y_1986_;
v___y_1981_ = v___y_1987_;
goto v___jp_1979_;
}
else
{
v___y_1980_ = v___y_1986_;
v___y_1981_ = v_top_1972_;
goto v___jp_1979_;
}
}
v___jp_1989_:
{
uint8_t v___x_1991_;
v___x_1991_ = lean_uint64_dec_le(v_viewport_1971_, v_content_1970_);
if (v___x_1991_ == 0)
{
uint64_t v___x_1992_;
v___x_1992_ = 0ULL;
v___y_1986_ = v___y_1990_;
v___y_1987_ = v___x_1992_;
goto v___jp_1985_;
}
else
{
uint64_t v___x_1993_;
v___x_1993_ = lean_uint64_sub(v_content_1970_, v_viewport_1971_);
v___y_1986_ = v___y_1990_;
v___y_1987_ = v___x_1993_;
goto v___jp_1985_;
}
}
}
}

LEAN_EXPORT uint64_t orb_stream_coalescer_step(uint8_t v_op_2015_, uint32_t v_shownLen_2016_, uint32_t v_pendingLen_2017_, uint32_t v_deltaLen_2018_){
_start:
{
uint32_t v___y_2020_; uint32_t v___y_2025_; uint8_t v___x_2033_; uint8_t v___x_2034_;
v___x_2033_ = 0;
v___x_2034_ = lean_uint8_dec_eq(v_op_2015_, v___x_2033_);
if (v___x_2034_ == 0)
{
uint8_t v___x_2035_; uint8_t v___x_2036_;
v___x_2035_ = 1;
v___x_2036_ = lean_uint8_dec_eq(v_op_2015_, v___x_2035_);
if (v___x_2036_ == 0)
{
uint64_t v___x_2037_;
v___x_2037_ = 0ULL;
return v___x_2037_;
}
else
{
uint32_t v___x_2038_; uint8_t v___x_2039_;
v___x_2038_ = 0;
v___x_2039_ = lean_uint32_dec_eq(v_pendingLen_2017_, v___x_2038_);
if (v___x_2039_ == 0)
{
uint32_t v___x_2040_; uint32_t v___x_2041_; uint8_t v___x_2042_;
v___x_2040_ = 4294967295;
v___x_2041_ = lean_uint32_sub(v___x_2040_, v_pendingLen_2017_);
v___x_2042_ = lean_uint32_dec_le(v_shownLen_2016_, v___x_2041_);
if (v___x_2042_ == 0)
{
v___y_2020_ = v___x_2040_;
goto v___jp_2019_;
}
else
{
uint32_t v___x_2043_;
v___x_2043_ = lean_uint32_add(v_shownLen_2016_, v_pendingLen_2017_);
v___y_2020_ = v___x_2043_;
goto v___jp_2019_;
}
}
else
{
uint64_t v___x_2044_;
v___x_2044_ = lean_uint32_to_uint64(v_shownLen_2016_);
return v___x_2044_;
}
}
}
else
{
uint32_t v___x_2045_; uint32_t v___x_2046_; uint8_t v___x_2047_;
v___x_2045_ = 4294967295;
v___x_2046_ = lean_uint32_sub(v___x_2045_, v_deltaLen_2018_);
v___x_2047_ = lean_uint32_dec_le(v_pendingLen_2017_, v___x_2046_);
if (v___x_2047_ == 0)
{
v___y_2025_ = v___x_2045_;
goto v___jp_2024_;
}
else
{
uint32_t v___x_2048_;
v___x_2048_ = lean_uint32_add(v_pendingLen_2017_, v_deltaLen_2018_);
v___y_2025_ = v___x_2048_;
goto v___jp_2024_;
}
}
v___jp_2019_:
{
uint64_t v___x_2021_; uint64_t v___x_2022_; uint64_t v___x_2023_;
v___x_2021_ = lean_uint32_to_uint64(v___y_2020_);
v___x_2022_ = 9223372036854775808ULL;
v___x_2023_ = lean_uint64_lor(v___x_2021_, v___x_2022_);
return v___x_2023_;
}
v___jp_2024_:
{
uint64_t v___x_2026_; uint64_t v___x_2027_; uint64_t v___x_2028_; uint64_t v___x_2029_; uint64_t v___x_2030_; uint64_t v___x_2031_; uint64_t v___x_2032_;
v___x_2026_ = lean_uint32_to_uint64(v_shownLen_2016_);
v___x_2027_ = lean_uint32_to_uint64(v___y_2025_);
v___x_2028_ = 2147483647ULL;
v___x_2029_ = lean_uint64_land(v___x_2027_, v___x_2028_);
v___x_2030_ = 32ULL;
v___x_2031_ = lean_uint64_shift_left(v___x_2029_, v___x_2030_);
v___x_2032_ = lean_uint64_lor(v___x_2026_, v___x_2031_);
return v___x_2032_;
}
}
}

LEAN_EXPORT uint64_t orb_stream_fence_step(uint8_t v_openKind_2116_, uint32_t v_openCount_2117_, uint8_t v_markerKind_2118_, uint32_t v_markerCount_2119_){
_start:
{
uint8_t v___y_2121_; uint32_t v___y_2122_; uint8_t v___y_2129_; uint8_t v___y_2134_; uint8_t v___x_2147_; uint8_t v___x_2151_;
v___x_2147_ = 0;
v___x_2151_ = lean_uint8_dec_eq(v_openKind_2116_, v___x_2147_);
if (v___x_2151_ == 0)
{
uint8_t v___x_2152_;
v___x_2152_ = lean_uint8_dec_eq(v_markerKind_2118_, v_openKind_2116_);
if (v___x_2152_ == 0)
{
v___y_2134_ = v_openKind_2116_;
goto v___jp_2133_;
}
else
{
uint8_t v___x_2153_;
v___x_2153_ = lean_uint32_dec_le(v_openCount_2117_, v_markerCount_2119_);
if (v___x_2153_ == 0)
{
v___y_2134_ = v_openKind_2116_;
goto v___jp_2133_;
}
else
{
uint32_t v___x_2154_; uint8_t v___x_2155_;
v___x_2154_ = 3;
v___x_2155_ = lean_uint32_dec_le(v___x_2154_, v_markerCount_2119_);
if (v___x_2155_ == 0)
{
v___y_2134_ = v_openKind_2116_;
goto v___jp_2133_;
}
else
{
v___y_2134_ = v___x_2147_;
goto v___jp_2133_;
}
}
}
}
else
{
uint8_t v___x_2156_; uint8_t v___x_2157_;
v___x_2156_ = 1;
v___x_2157_ = lean_uint8_dec_eq(v_markerKind_2118_, v___x_2156_);
if (v___x_2157_ == 0)
{
uint8_t v___x_2158_; uint8_t v___x_2159_;
v___x_2158_ = 2;
v___x_2159_ = lean_uint8_dec_eq(v_markerKind_2118_, v___x_2158_);
if (v___x_2159_ == 0)
{
v___y_2134_ = v___x_2147_;
goto v___jp_2133_;
}
else
{
goto v___jp_2148_;
}
}
else
{
goto v___jp_2148_;
}
}
v___jp_2120_:
{
uint64_t v___x_2123_; uint64_t v___x_2124_; uint64_t v___x_2125_; uint64_t v___x_2126_; uint64_t v___x_2127_;
v___x_2123_ = lean_uint8_to_uint64(v___y_2121_);
v___x_2124_ = lean_uint32_to_uint64(v___y_2122_);
v___x_2125_ = 32ULL;
v___x_2126_ = lean_uint64_shift_left(v___x_2124_, v___x_2125_);
v___x_2127_ = lean_uint64_lor(v___x_2123_, v___x_2126_);
return v___x_2127_;
}
v___jp_2128_:
{
uint32_t v___x_2130_; uint8_t v___x_2131_;
v___x_2130_ = 3;
v___x_2131_ = lean_uint32_dec_le(v___x_2130_, v_markerCount_2119_);
if (v___x_2131_ == 0)
{
uint32_t v___x_2132_;
v___x_2132_ = 0;
v___y_2121_ = v___y_2129_;
v___y_2122_ = v___x_2132_;
goto v___jp_2120_;
}
else
{
v___y_2121_ = v___y_2129_;
v___y_2122_ = v_markerCount_2119_;
goto v___jp_2120_;
}
}
v___jp_2133_:
{
uint8_t v___x_2135_; uint8_t v___x_2136_;
v___x_2135_ = 0;
v___x_2136_ = lean_uint8_dec_eq(v_openKind_2116_, v___x_2135_);
if (v___x_2136_ == 0)
{
uint8_t v___x_2137_;
v___x_2137_ = lean_uint8_dec_eq(v_markerKind_2118_, v_openKind_2116_);
if (v___x_2137_ == 0)
{
v___y_2121_ = v___y_2134_;
v___y_2122_ = v_openCount_2117_;
goto v___jp_2120_;
}
else
{
uint8_t v___x_2138_;
v___x_2138_ = lean_uint32_dec_le(v_openCount_2117_, v_markerCount_2119_);
if (v___x_2138_ == 0)
{
v___y_2121_ = v___y_2134_;
v___y_2122_ = v_openCount_2117_;
goto v___jp_2120_;
}
else
{
uint32_t v___x_2139_; uint8_t v___x_2140_;
v___x_2139_ = 3;
v___x_2140_ = lean_uint32_dec_le(v___x_2139_, v_markerCount_2119_);
if (v___x_2140_ == 0)
{
v___y_2121_ = v___y_2134_;
v___y_2122_ = v_openCount_2117_;
goto v___jp_2120_;
}
else
{
uint32_t v___x_2141_;
v___x_2141_ = 0;
v___y_2121_ = v___y_2134_;
v___y_2122_ = v___x_2141_;
goto v___jp_2120_;
}
}
}
}
else
{
uint8_t v___x_2142_; uint8_t v___x_2143_;
v___x_2142_ = 1;
v___x_2143_ = lean_uint8_dec_eq(v_markerKind_2118_, v___x_2142_);
if (v___x_2143_ == 0)
{
uint8_t v___x_2144_; uint8_t v___x_2145_;
v___x_2144_ = 2;
v___x_2145_ = lean_uint8_dec_eq(v_markerKind_2118_, v___x_2144_);
if (v___x_2145_ == 0)
{
uint32_t v___x_2146_;
v___x_2146_ = 0;
v___y_2121_ = v___y_2134_;
v___y_2122_ = v___x_2146_;
goto v___jp_2120_;
}
else
{
v___y_2129_ = v___y_2134_;
goto v___jp_2128_;
}
}
else
{
v___y_2129_ = v___y_2134_;
goto v___jp_2128_;
}
}
}
v___jp_2148_:
{
uint32_t v___x_2149_; uint8_t v___x_2150_;
v___x_2149_ = 3;
v___x_2150_ = lean_uint32_dec_le(v___x_2149_, v_markerCount_2119_);
if (v___x_2150_ == 0)
{
v___y_2134_ = v___x_2147_;
goto v___jp_2133_;
}
else
{
v___y_2134_ = v_markerKind_2118_;
goto v___jp_2133_;
}
}
}
}

LEAN_EXPORT uint64_t orb_stream_commit_step(uint8_t v_tick_2170_, uint8_t v_openKind_2171_, uint32_t v_openCount_2172_, uint8_t v_lineBlank_2173_, uint8_t v_lineTick_2174_, uint8_t v_markerKind_2175_, uint32_t v_markerCount_2176_, uint32_t v_pos_2177_, uint32_t v_commit_2178_){
_start:
{
uint32_t v___y_2180_; uint32_t v___y_2181_; uint8_t v___y_2182_; uint32_t v___y_2183_; uint8_t v___y_2193_; uint32_t v___y_2194_; uint8_t v___y_2195_; uint32_t v___y_2196_; uint8_t v___x_2199_; uint8_t v___y_2201_; uint8_t v___y_2202_; uint8_t v___y_2203_; uint32_t v___y_2204_; uint32_t v___y_2212_; uint8_t v___y_2213_; uint8_t v___y_2214_; uint8_t v___y_2215_; uint32_t v___y_2218_; uint8_t v___y_2219_; uint8_t v___y_2220_; uint8_t v___y_2223_; uint8_t v___y_2224_; uint32_t v___y_2225_; uint8_t v___y_2231_; uint8_t v___y_2232_; uint8_t v___y_2239_; uint8_t v___y_2240_; uint8_t v___y_2244_; uint8_t v___x_2254_;
v___x_2199_ = 1;
v___x_2254_ = lean_uint8_dec_eq(v_lineTick_2174_, v___x_2199_);
if (v___x_2254_ == 0)
{
uint8_t v___x_2255_;
v___x_2255_ = lean_uint8_dec_eq(v_tick_2170_, v___x_2199_);
if (v___x_2255_ == 0)
{
uint8_t v___x_2256_;
v___x_2256_ = 0;
v___y_2244_ = v___x_2256_;
goto v___jp_2243_;
}
else
{
v___y_2244_ = v___x_2199_;
goto v___jp_2243_;
}
}
else
{
uint8_t v___x_2257_;
v___x_2257_ = lean_uint8_dec_eq(v_tick_2170_, v___x_2199_);
if (v___x_2257_ == 0)
{
v___y_2244_ = v___x_2199_;
goto v___jp_2243_;
}
else
{
uint8_t v___x_2258_;
v___x_2258_ = 0;
v___y_2244_ = v___x_2258_;
goto v___jp_2243_;
}
}
v___jp_2179_:
{
uint32_t v___x_2184_; uint32_t v___x_2185_; uint32_t v_lo32_2186_; uint64_t v___x_2187_; uint64_t v___x_2188_; uint64_t v___x_2189_; uint64_t v___x_2190_; uint64_t v___x_2191_;
v___x_2184_ = lean_uint8_to_uint32(v___y_2182_);
v___x_2185_ = lean_uint32_lor(v___x_2184_, v___y_2180_);
v_lo32_2186_ = lean_uint32_lor(v___x_2185_, v___y_2183_);
v___x_2187_ = lean_uint32_to_uint64(v_lo32_2186_);
v___x_2188_ = lean_uint32_to_uint64(v___y_2181_);
v___x_2189_ = 32ULL;
v___x_2190_ = lean_uint64_shift_left(v___x_2188_, v___x_2189_);
v___x_2191_ = lean_uint64_lor(v___x_2187_, v___x_2190_);
return v___x_2191_;
}
v___jp_2192_:
{
if (v___y_2195_ == 0)
{
uint32_t v___x_2197_;
v___x_2197_ = 0;
v___y_2180_ = v___y_2196_;
v___y_2181_ = v___y_2194_;
v___y_2182_ = v___y_2193_;
v___y_2183_ = v___x_2197_;
goto v___jp_2179_;
}
else
{
uint32_t v___x_2198_;
v___x_2198_ = 65536;
v___y_2180_ = v___y_2196_;
v___y_2181_ = v___y_2194_;
v___y_2182_ = v___y_2193_;
v___y_2183_ = v___x_2198_;
goto v___jp_2179_;
}
}
v___jp_2200_:
{
uint8_t v___x_2205_;
v___x_2205_ = lean_uint8_dec_eq(v___y_2203_, v___x_2199_);
if (v___x_2205_ == 0)
{
uint8_t v___x_2206_; uint8_t v___x_2207_;
v___x_2206_ = 2;
v___x_2207_ = lean_uint8_dec_eq(v___y_2203_, v___x_2206_);
if (v___x_2207_ == 0)
{
uint32_t v___x_2208_;
v___x_2208_ = 0;
v___y_2193_ = v___y_2201_;
v___y_2194_ = v___y_2204_;
v___y_2195_ = v___y_2202_;
v___y_2196_ = v___x_2208_;
goto v___jp_2192_;
}
else
{
uint32_t v___x_2209_;
v___x_2209_ = 512;
v___y_2193_ = v___y_2201_;
v___y_2194_ = v___y_2204_;
v___y_2195_ = v___y_2202_;
v___y_2196_ = v___x_2209_;
goto v___jp_2192_;
}
}
else
{
uint32_t v___x_2210_;
v___x_2210_ = 256;
v___y_2193_ = v___y_2201_;
v___y_2194_ = v___y_2204_;
v___y_2195_ = v___y_2202_;
v___y_2196_ = v___x_2210_;
goto v___jp_2192_;
}
}
v___jp_2211_:
{
uint8_t v___x_2216_;
v___x_2216_ = lean_uint8_dec_eq(v___y_2215_, v___x_2199_);
if (v___x_2216_ == 0)
{
v___y_2201_ = v___y_2213_;
v___y_2202_ = v___x_2216_;
v___y_2203_ = v___y_2214_;
v___y_2204_ = v_commit_2178_;
goto v___jp_2200_;
}
else
{
v___y_2201_ = v___y_2213_;
v___y_2202_ = v___x_2216_;
v___y_2203_ = v___y_2214_;
v___y_2204_ = v___y_2212_;
goto v___jp_2200_;
}
}
v___jp_2217_:
{
uint8_t v___x_2221_;
v___x_2221_ = 0;
v___y_2212_ = v___y_2218_;
v___y_2213_ = v___y_2219_;
v___y_2214_ = v___y_2220_;
v___y_2215_ = v___x_2221_;
goto v___jp_2211_;
}
v___jp_2222_:
{
uint8_t v___x_2226_;
v___x_2226_ = lean_uint8_dec_eq(v_lineBlank_2173_, v___x_2199_);
if (v___x_2226_ == 0)
{
v___y_2218_ = v___y_2225_;
v___y_2219_ = v___y_2223_;
v___y_2220_ = v___y_2224_;
goto v___jp_2217_;
}
else
{
uint8_t v___x_2227_; uint8_t v___x_2228_;
v___x_2227_ = 0;
v___x_2228_ = lean_uint8_dec_eq(v___y_2223_, v___x_2227_);
if (v___x_2228_ == 0)
{
v___y_2218_ = v___y_2225_;
v___y_2219_ = v___y_2223_;
v___y_2220_ = v___y_2224_;
goto v___jp_2217_;
}
else
{
uint8_t v___x_2229_;
v___x_2229_ = lean_uint8_dec_eq(v___y_2224_, v___x_2227_);
if (v___x_2229_ == 0)
{
v___y_2218_ = v___y_2225_;
v___y_2219_ = v___y_2223_;
v___y_2220_ = v___y_2224_;
goto v___jp_2217_;
}
else
{
v___y_2212_ = v___y_2225_;
v___y_2213_ = v___y_2223_;
v___y_2214_ = v___y_2224_;
v___y_2215_ = v___x_2199_;
goto v___jp_2211_;
}
}
}
}
v___jp_2230_:
{
uint32_t v___x_2233_; uint8_t v___x_2234_;
v___x_2233_ = 4294967294;
v___x_2234_ = lean_uint32_dec_le(v_pos_2177_, v___x_2233_);
if (v___x_2234_ == 0)
{
uint32_t v___x_2235_;
v___x_2235_ = 4294967295;
v___y_2223_ = v___y_2231_;
v___y_2224_ = v___y_2232_;
v___y_2225_ = v___x_2235_;
goto v___jp_2222_;
}
else
{
uint32_t v___x_2236_; uint32_t v___x_2237_;
v___x_2236_ = 1;
v___x_2237_ = lean_uint32_add(v_pos_2177_, v___x_2236_);
v___y_2223_ = v___y_2231_;
v___y_2224_ = v___y_2232_;
v___y_2225_ = v___x_2237_;
goto v___jp_2222_;
}
}
v___jp_2238_:
{
uint32_t v___x_2241_; uint8_t v___x_2242_;
v___x_2241_ = 3;
v___x_2242_ = lean_uint32_dec_le(v___x_2241_, v_markerCount_2176_);
if (v___x_2242_ == 0)
{
v___y_2231_ = v___y_2240_;
v___y_2232_ = v___y_2239_;
goto v___jp_2230_;
}
else
{
v___y_2231_ = v___y_2240_;
v___y_2232_ = v_markerKind_2175_;
goto v___jp_2230_;
}
}
v___jp_2243_:
{
uint8_t v___x_2245_; uint8_t v___x_2246_;
v___x_2245_ = 0;
v___x_2246_ = lean_uint8_dec_eq(v_openKind_2171_, v___x_2245_);
if (v___x_2246_ == 0)
{
uint8_t v___x_2247_;
v___x_2247_ = lean_uint8_dec_eq(v_markerKind_2175_, v_openKind_2171_);
if (v___x_2247_ == 0)
{
v___y_2231_ = v___y_2244_;
v___y_2232_ = v_openKind_2171_;
goto v___jp_2230_;
}
else
{
uint8_t v___x_2248_;
v___x_2248_ = lean_uint32_dec_le(v_openCount_2172_, v_markerCount_2176_);
if (v___x_2248_ == 0)
{
v___y_2231_ = v___y_2244_;
v___y_2232_ = v_openKind_2171_;
goto v___jp_2230_;
}
else
{
uint32_t v___x_2249_; uint8_t v___x_2250_;
v___x_2249_ = 3;
v___x_2250_ = lean_uint32_dec_le(v___x_2249_, v_markerCount_2176_);
if (v___x_2250_ == 0)
{
v___y_2231_ = v___y_2244_;
v___y_2232_ = v_openKind_2171_;
goto v___jp_2230_;
}
else
{
v___y_2231_ = v___y_2244_;
v___y_2232_ = v___x_2245_;
goto v___jp_2230_;
}
}
}
}
else
{
uint8_t v___x_2251_;
v___x_2251_ = lean_uint8_dec_eq(v_markerKind_2175_, v___x_2199_);
if (v___x_2251_ == 0)
{
uint8_t v___x_2252_; uint8_t v___x_2253_;
v___x_2252_ = 2;
v___x_2253_ = lean_uint8_dec_eq(v_markerKind_2175_, v___x_2252_);
if (v___x_2253_ == 0)
{
v___y_2231_ = v___y_2244_;
v___y_2232_ = v___x_2245_;
goto v___jp_2230_;
}
else
{
v___y_2239_ = v___x_2245_;
v___y_2240_ = v___y_2244_;
goto v___jp_2238_;
}
}
else
{
v___y_2239_ = v___x_2245_;
v___y_2240_ = v___y_2244_;
goto v___jp_2238_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_stream_token_cost_step(uint64_t v_prevCost_2279_, uint64_t v_newAdvance_2280_, uint64_t v_tailBytes_2281_){
_start:
{
uint64_t v___y_2283_; uint64_t v___x_2288_; uint64_t v___x_2289_; uint8_t v___x_2290_;
v___x_2288_ = 18446744073709551615ULL;
v___x_2289_ = lean_uint64_sub(v___x_2288_, v_tailBytes_2281_);
v___x_2290_ = lean_uint64_dec_le(v_newAdvance_2280_, v___x_2289_);
if (v___x_2290_ == 0)
{
v___y_2283_ = v___x_2288_;
goto v___jp_2282_;
}
else
{
uint64_t v___x_2291_;
v___x_2291_ = lean_uint64_add(v_newAdvance_2280_, v_tailBytes_2281_);
v___y_2283_ = v___x_2291_;
goto v___jp_2282_;
}
v___jp_2282_:
{
uint64_t v___x_2284_; uint64_t v___x_2285_; uint8_t v___x_2286_;
v___x_2284_ = 18446744073709551615ULL;
v___x_2285_ = lean_uint64_sub(v___x_2284_, v___y_2283_);
v___x_2286_ = lean_uint64_dec_le(v_prevCost_2279_, v___x_2285_);
if (v___x_2286_ == 0)
{
return v___x_2284_;
}
else
{
uint64_t v___x_2287_;
v___x_2287_ = lean_uint64_add(v_prevCost_2279_, v___y_2283_);
return v___x_2287_;
}
}
}
}

LEAN_EXPORT uint8_t orb_mission_state_classify(uint8_t v_stateId_2300_){
_start:
{
uint8_t v___x_2301_; uint8_t v___x_2302_;
v___x_2301_ = 8;
v___x_2302_ = lean_uint8_dec_le(v_stateId_2300_, v___x_2301_);
if (v___x_2302_ == 0)
{
uint8_t v___x_2303_; uint8_t v___x_2304_;
v___x_2303_ = 10;
v___x_2304_ = lean_uint8_dec_le(v_stateId_2300_, v___x_2303_);
if (v___x_2304_ == 0)
{
uint8_t v___x_2305_; uint8_t v___x_2306_;
v___x_2305_ = 15;
v___x_2306_ = lean_uint8_dec_le(v_stateId_2300_, v___x_2305_);
if (v___x_2306_ == 0)
{
uint8_t v___x_2307_; uint8_t v___x_2308_;
v___x_2307_ = 16;
v___x_2308_ = lean_uint8_dec_eq(v_stateId_2300_, v___x_2307_);
if (v___x_2308_ == 0)
{
uint8_t v___x_2309_; uint8_t v___x_2310_;
v___x_2309_ = 21;
v___x_2310_ = lean_uint8_dec_le(v_stateId_2300_, v___x_2309_);
if (v___x_2310_ == 0)
{
uint8_t v___x_2311_; uint8_t v___x_2312_;
v___x_2311_ = 23;
v___x_2312_ = lean_uint8_dec_le(v_stateId_2300_, v___x_2311_);
if (v___x_2312_ == 0)
{
uint8_t v___x_2313_; uint8_t v___x_2314_;
v___x_2313_ = 24;
v___x_2314_ = lean_uint8_dec_eq(v_stateId_2300_, v___x_2313_);
if (v___x_2314_ == 0)
{
uint8_t v___x_2315_; uint8_t v___x_2316_;
v___x_2315_ = 26;
v___x_2316_ = lean_uint8_dec_le(v_stateId_2300_, v___x_2315_);
if (v___x_2316_ == 0)
{
uint8_t v___x_2317_; uint8_t v___x_2318_;
v___x_2317_ = 28;
v___x_2318_ = lean_uint8_dec_le(v_stateId_2300_, v___x_2317_);
if (v___x_2318_ == 0)
{
uint8_t v___x_2319_;
v___x_2319_ = 9;
return v___x_2319_;
}
else
{
return v___x_2301_;
}
}
else
{
uint8_t v___x_2320_;
v___x_2320_ = 7;
return v___x_2320_;
}
}
else
{
uint8_t v___x_2321_;
v___x_2321_ = 5;
return v___x_2321_;
}
}
else
{
uint8_t v___x_2322_;
v___x_2322_ = 6;
return v___x_2322_;
}
}
else
{
uint8_t v___x_2323_;
v___x_2323_ = 2;
return v___x_2323_;
}
}
else
{
uint8_t v___x_2324_;
v___x_2324_ = 1;
return v___x_2324_;
}
}
else
{
uint8_t v___x_2325_;
v___x_2325_ = 0;
return v___x_2325_;
}
}
else
{
uint8_t v___x_2326_;
v___x_2326_ = 4;
return v___x_2326_;
}
}
else
{
uint8_t v___x_2327_;
v___x_2327_ = 3;
return v___x_2327_;
}
}
}

LEAN_EXPORT uint8_t orb_mission_sort_rank(uint8_t v_stateId_2332_){
_start:
{
uint8_t v___x_2333_; uint8_t v___x_2334_;
v___x_2333_ = 8;
v___x_2334_ = lean_uint8_dec_le(v_stateId_2332_, v___x_2333_);
if (v___x_2334_ == 0)
{
uint8_t v___x_2335_; uint8_t v___x_2336_;
v___x_2335_ = 10;
v___x_2336_ = lean_uint8_dec_le(v_stateId_2332_, v___x_2335_);
if (v___x_2336_ == 0)
{
uint8_t v___x_2337_; uint8_t v___x_2338_;
v___x_2337_ = 15;
v___x_2338_ = lean_uint8_dec_le(v_stateId_2332_, v___x_2337_);
if (v___x_2338_ == 0)
{
uint8_t v___x_2339_; uint8_t v___x_2340_;
v___x_2339_ = 16;
v___x_2340_ = lean_uint8_dec_eq(v_stateId_2332_, v___x_2339_);
if (v___x_2340_ == 0)
{
uint8_t v___x_2341_; uint8_t v___x_2342_;
v___x_2341_ = 21;
v___x_2342_ = lean_uint8_dec_le(v_stateId_2332_, v___x_2341_);
if (v___x_2342_ == 0)
{
uint8_t v___x_2343_; uint8_t v___x_2344_;
v___x_2343_ = 23;
v___x_2344_ = lean_uint8_dec_le(v_stateId_2332_, v___x_2343_);
if (v___x_2344_ == 0)
{
uint8_t v___x_2345_; uint8_t v___x_2346_;
v___x_2345_ = 24;
v___x_2346_ = lean_uint8_dec_eq(v_stateId_2332_, v___x_2345_);
if (v___x_2346_ == 0)
{
uint8_t v___x_2347_; uint8_t v___x_2348_;
v___x_2347_ = 26;
v___x_2348_ = lean_uint8_dec_le(v_stateId_2332_, v___x_2347_);
if (v___x_2348_ == 0)
{
uint8_t v___x_2349_; uint8_t v___x_2350_;
v___x_2349_ = 28;
v___x_2350_ = lean_uint8_dec_le(v_stateId_2332_, v___x_2349_);
if (v___x_2350_ == 0)
{
uint8_t v___x_2351_;
v___x_2351_ = 9;
return v___x_2351_;
}
else
{
return v___x_2333_;
}
}
else
{
uint8_t v___x_2352_;
v___x_2352_ = 7;
return v___x_2352_;
}
}
else
{
uint8_t v___x_2353_;
v___x_2353_ = 5;
return v___x_2353_;
}
}
else
{
uint8_t v___x_2354_;
v___x_2354_ = 6;
return v___x_2354_;
}
}
else
{
uint8_t v___x_2355_;
v___x_2355_ = 2;
return v___x_2355_;
}
}
else
{
uint8_t v___x_2356_;
v___x_2356_ = 1;
return v___x_2356_;
}
}
else
{
uint8_t v___x_2357_;
v___x_2357_ = 0;
return v___x_2357_;
}
}
else
{
uint8_t v___x_2358_;
v___x_2358_ = 4;
return v___x_2358_;
}
}
else
{
uint8_t v___x_2359_;
v___x_2359_ = 3;
return v___x_2359_;
}
}
}

LEAN_EXPORT uint32_t orb_mission_flags(uint8_t v_stateId_2450_){
_start:
{
uint32_t v___y_2452_; uint8_t v___y_2490_; uint8_t v___x_2516_; uint8_t v___x_2517_;
v___x_2516_ = 8;
v___x_2517_ = lean_uint8_dec_le(v_stateId_2450_, v___x_2516_);
if (v___x_2517_ == 0)
{
uint8_t v___x_2518_; uint8_t v___x_2519_;
v___x_2518_ = 10;
v___x_2519_ = lean_uint8_dec_le(v_stateId_2450_, v___x_2518_);
if (v___x_2519_ == 0)
{
uint8_t v___x_2520_; uint8_t v___x_2521_;
v___x_2520_ = 15;
v___x_2521_ = lean_uint8_dec_le(v_stateId_2450_, v___x_2520_);
if (v___x_2521_ == 0)
{
uint8_t v___x_2522_; uint8_t v___x_2523_;
v___x_2522_ = 16;
v___x_2523_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2522_);
if (v___x_2523_ == 0)
{
uint8_t v___x_2524_; uint8_t v___x_2525_;
v___x_2524_ = 21;
v___x_2525_ = lean_uint8_dec_le(v_stateId_2450_, v___x_2524_);
if (v___x_2525_ == 0)
{
uint8_t v___x_2526_; uint8_t v___x_2527_;
v___x_2526_ = 23;
v___x_2527_ = lean_uint8_dec_le(v_stateId_2450_, v___x_2526_);
if (v___x_2527_ == 0)
{
uint8_t v___x_2528_; uint8_t v___x_2529_;
v___x_2528_ = 24;
v___x_2529_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2528_);
if (v___x_2529_ == 0)
{
uint8_t v___x_2530_; uint8_t v___x_2531_;
v___x_2530_ = 26;
v___x_2531_ = lean_uint8_dec_le(v_stateId_2450_, v___x_2530_);
if (v___x_2531_ == 0)
{
uint8_t v___x_2532_; uint8_t v___x_2533_;
v___x_2532_ = 28;
v___x_2533_ = lean_uint8_dec_le(v_stateId_2450_, v___x_2532_);
if (v___x_2533_ == 0)
{
uint8_t v___x_2534_;
v___x_2534_ = 9;
v___y_2490_ = v___x_2534_;
goto v___jp_2489_;
}
else
{
v___y_2490_ = v___x_2516_;
goto v___jp_2489_;
}
}
else
{
uint8_t v___x_2535_;
v___x_2535_ = 7;
v___y_2490_ = v___x_2535_;
goto v___jp_2489_;
}
}
else
{
uint8_t v___x_2536_;
v___x_2536_ = 5;
v___y_2490_ = v___x_2536_;
goto v___jp_2489_;
}
}
else
{
uint8_t v___x_2537_;
v___x_2537_ = 6;
v___y_2490_ = v___x_2537_;
goto v___jp_2489_;
}
}
else
{
uint8_t v___x_2538_;
v___x_2538_ = 2;
v___y_2490_ = v___x_2538_;
goto v___jp_2489_;
}
}
else
{
uint8_t v___x_2539_;
v___x_2539_ = 1;
v___y_2490_ = v___x_2539_;
goto v___jp_2489_;
}
}
else
{
uint8_t v___x_2540_;
v___x_2540_ = 0;
v___y_2490_ = v___x_2540_;
goto v___jp_2489_;
}
}
else
{
uint8_t v___x_2541_;
v___x_2541_ = 4;
v___y_2490_ = v___x_2541_;
goto v___jp_2489_;
}
}
else
{
uint8_t v___x_2542_;
v___x_2542_ = 3;
v___y_2490_ = v___x_2542_;
goto v___jp_2489_;
}
v___jp_2451_:
{
uint8_t v___x_2453_; uint8_t v___x_2454_;
v___x_2453_ = 11;
v___x_2454_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2453_);
if (v___x_2454_ == 0)
{
uint8_t v___x_2455_; uint8_t v___x_2456_;
v___x_2455_ = 12;
v___x_2456_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2455_);
if (v___x_2456_ == 0)
{
uint8_t v___x_2457_; uint8_t v___x_2458_;
v___x_2457_ = 24;
v___x_2458_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2457_);
if (v___x_2458_ == 0)
{
uint8_t v___x_2459_; uint8_t v___x_2460_;
v___x_2459_ = 25;
v___x_2460_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2459_);
if (v___x_2460_ == 0)
{
uint8_t v___x_2461_; uint8_t v___x_2462_;
v___x_2461_ = 26;
v___x_2462_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2461_);
if (v___x_2462_ == 0)
{
uint8_t v___x_2463_; uint8_t v___x_2464_;
v___x_2463_ = 16;
v___x_2464_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2463_);
if (v___x_2464_ == 0)
{
uint8_t v___x_2465_; uint8_t v___x_2466_;
v___x_2465_ = 17;
v___x_2466_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2465_);
if (v___x_2466_ == 0)
{
uint8_t v___x_2467_; uint8_t v___x_2468_;
v___x_2467_ = 20;
v___x_2468_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2467_);
if (v___x_2468_ == 0)
{
uint8_t v___x_2469_; uint8_t v___x_2470_;
v___x_2469_ = 22;
v___x_2470_ = lean_uint8_dec_eq(v_stateId_2450_, v___x_2469_);
if (v___x_2470_ == 0)
{
return v___y_2452_;
}
else
{
uint32_t v___x_2471_; uint32_t v___x_2472_;
v___x_2471_ = 24;
v___x_2472_ = lean_uint32_lor(v___y_2452_, v___x_2471_);
return v___x_2472_;
}
}
else
{
uint32_t v___x_2473_; uint32_t v___x_2474_;
v___x_2473_ = 24;
v___x_2474_ = lean_uint32_lor(v___y_2452_, v___x_2473_);
return v___x_2474_;
}
}
else
{
uint32_t v___x_2475_; uint32_t v___x_2476_;
v___x_2475_ = 24;
v___x_2476_ = lean_uint32_lor(v___y_2452_, v___x_2475_);
return v___x_2476_;
}
}
else
{
uint32_t v___x_2477_; uint32_t v___x_2478_;
v___x_2477_ = 24;
v___x_2478_ = lean_uint32_lor(v___y_2452_, v___x_2477_);
return v___x_2478_;
}
}
else
{
uint32_t v___x_2479_; uint32_t v___x_2480_;
v___x_2479_ = 8;
v___x_2480_ = lean_uint32_lor(v___y_2452_, v___x_2479_);
return v___x_2480_;
}
}
else
{
uint32_t v___x_2481_; uint32_t v___x_2482_;
v___x_2481_ = 8;
v___x_2482_ = lean_uint32_lor(v___y_2452_, v___x_2481_);
return v___x_2482_;
}
}
else
{
uint32_t v___x_2483_; uint32_t v___x_2484_;
v___x_2483_ = 8;
v___x_2484_ = lean_uint32_lor(v___y_2452_, v___x_2483_);
return v___x_2484_;
}
}
else
{
uint32_t v___x_2485_; uint32_t v___x_2486_;
v___x_2485_ = 8;
v___x_2486_ = lean_uint32_lor(v___y_2452_, v___x_2485_);
return v___x_2486_;
}
}
else
{
uint32_t v___x_2487_; uint32_t v___x_2488_;
v___x_2487_ = 8;
v___x_2488_ = lean_uint32_lor(v___y_2452_, v___x_2487_);
return v___x_2488_;
}
}
v___jp_2489_:
{
uint8_t v___x_2491_; uint8_t v___x_2492_;
v___x_2491_ = 0;
v___x_2492_ = lean_uint8_dec_eq(v___y_2490_, v___x_2491_);
if (v___x_2492_ == 0)
{
uint8_t v___x_2493_; uint8_t v___x_2494_;
v___x_2493_ = 1;
v___x_2494_ = lean_uint8_dec_eq(v___y_2490_, v___x_2493_);
if (v___x_2494_ == 0)
{
uint8_t v___x_2495_; uint8_t v___x_2496_;
v___x_2495_ = 2;
v___x_2496_ = lean_uint8_dec_eq(v___y_2490_, v___x_2495_);
if (v___x_2496_ == 0)
{
uint8_t v___x_2497_; uint8_t v___x_2498_;
v___x_2497_ = 3;
v___x_2498_ = lean_uint8_dec_eq(v___y_2490_, v___x_2497_);
if (v___x_2498_ == 0)
{
uint8_t v___x_2499_; uint8_t v___x_2500_;
v___x_2499_ = 4;
v___x_2500_ = lean_uint8_dec_eq(v___y_2490_, v___x_2499_);
if (v___x_2500_ == 0)
{
uint8_t v___x_2501_; uint8_t v___x_2502_;
v___x_2501_ = 7;
v___x_2502_ = lean_uint8_dec_eq(v___y_2490_, v___x_2501_);
if (v___x_2502_ == 0)
{
uint8_t v___x_2503_; uint8_t v___x_2504_;
v___x_2503_ = 6;
v___x_2504_ = lean_uint8_dec_eq(v___y_2490_, v___x_2503_);
if (v___x_2504_ == 0)
{
uint8_t v___x_2505_; uint8_t v___x_2506_;
v___x_2505_ = 8;
v___x_2506_ = lean_uint8_dec_eq(v___y_2490_, v___x_2505_);
if (v___x_2506_ == 0)
{
uint32_t v___x_2507_;
v___x_2507_ = 0;
v___y_2452_ = v___x_2507_;
goto v___jp_2451_;
}
else
{
uint32_t v___x_2508_;
v___x_2508_ = 128;
v___y_2452_ = v___x_2508_;
goto v___jp_2451_;
}
}
else
{
uint32_t v___x_2509_;
v___x_2509_ = 128;
v___y_2452_ = v___x_2509_;
goto v___jp_2451_;
}
}
else
{
uint32_t v___x_2510_;
v___x_2510_ = 194;
v___y_2452_ = v___x_2510_;
goto v___jp_2451_;
}
}
else
{
uint32_t v___x_2511_;
v___x_2511_ = 1;
v___y_2452_ = v___x_2511_;
goto v___jp_2451_;
}
}
else
{
uint32_t v___x_2512_;
v___x_2512_ = 1;
v___y_2452_ = v___x_2512_;
goto v___jp_2451_;
}
}
else
{
uint32_t v___x_2513_;
v___x_2513_ = 166;
v___y_2452_ = v___x_2513_;
goto v___jp_2451_;
}
}
else
{
uint32_t v___x_2514_;
v___x_2514_ = 36;
v___y_2452_ = v___x_2514_;
goto v___jp_2451_;
}
}
else
{
uint32_t v___x_2515_;
v___x_2515_ = 4;
v___y_2452_ = v___x_2515_;
goto v___jp_2451_;
}
}
}
}

LEAN_EXPORT uint8_t orb_mission_inbox_section(uint8_t v_stateId_2547_){
_start:
{
uint8_t v___y_2549_; uint8_t v___x_2583_; uint8_t v___x_2584_;
v___x_2583_ = 8;
v___x_2584_ = lean_uint8_dec_le(v_stateId_2547_, v___x_2583_);
if (v___x_2584_ == 0)
{
uint8_t v___x_2585_; uint8_t v___x_2586_;
v___x_2585_ = 10;
v___x_2586_ = lean_uint8_dec_le(v_stateId_2547_, v___x_2585_);
if (v___x_2586_ == 0)
{
uint8_t v___x_2587_; uint8_t v___x_2588_;
v___x_2587_ = 15;
v___x_2588_ = lean_uint8_dec_le(v_stateId_2547_, v___x_2587_);
if (v___x_2588_ == 0)
{
uint8_t v___x_2589_; uint8_t v___x_2590_;
v___x_2589_ = 16;
v___x_2590_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2589_);
if (v___x_2590_ == 0)
{
uint8_t v___x_2591_; uint8_t v___x_2592_;
v___x_2591_ = 21;
v___x_2592_ = lean_uint8_dec_le(v_stateId_2547_, v___x_2591_);
if (v___x_2592_ == 0)
{
uint8_t v___x_2593_; uint8_t v___x_2594_;
v___x_2593_ = 23;
v___x_2594_ = lean_uint8_dec_le(v_stateId_2547_, v___x_2593_);
if (v___x_2594_ == 0)
{
uint8_t v___x_2595_; uint8_t v___x_2596_;
v___x_2595_ = 24;
v___x_2596_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2595_);
if (v___x_2596_ == 0)
{
uint8_t v___x_2597_; uint8_t v___x_2598_;
v___x_2597_ = 26;
v___x_2598_ = lean_uint8_dec_le(v_stateId_2547_, v___x_2597_);
if (v___x_2598_ == 0)
{
uint8_t v___x_2599_; uint8_t v___x_2600_;
v___x_2599_ = 28;
v___x_2600_ = lean_uint8_dec_le(v_stateId_2547_, v___x_2599_);
if (v___x_2600_ == 0)
{
uint8_t v___x_2601_;
v___x_2601_ = 9;
v___y_2549_ = v___x_2601_;
goto v___jp_2548_;
}
else
{
v___y_2549_ = v___x_2583_;
goto v___jp_2548_;
}
}
else
{
uint8_t v___x_2602_;
v___x_2602_ = 7;
v___y_2549_ = v___x_2602_;
goto v___jp_2548_;
}
}
else
{
uint8_t v___x_2603_;
v___x_2603_ = 5;
v___y_2549_ = v___x_2603_;
goto v___jp_2548_;
}
}
else
{
uint8_t v___x_2604_;
v___x_2604_ = 6;
v___y_2549_ = v___x_2604_;
goto v___jp_2548_;
}
}
else
{
uint8_t v___x_2605_;
v___x_2605_ = 2;
v___y_2549_ = v___x_2605_;
goto v___jp_2548_;
}
}
else
{
uint8_t v___x_2606_;
v___x_2606_ = 1;
v___y_2549_ = v___x_2606_;
goto v___jp_2548_;
}
}
else
{
uint8_t v___x_2607_;
v___x_2607_ = 0;
v___y_2549_ = v___x_2607_;
goto v___jp_2548_;
}
}
else
{
uint8_t v___x_2608_;
v___x_2608_ = 4;
v___y_2549_ = v___x_2608_;
goto v___jp_2548_;
}
}
else
{
uint8_t v___x_2609_;
v___x_2609_ = 3;
v___y_2549_ = v___x_2609_;
goto v___jp_2548_;
}
v___jp_2548_:
{
uint8_t v___x_2550_; uint8_t v___x_2551_;
v___x_2550_ = 3;
v___x_2551_ = lean_uint8_dec_eq(v___y_2549_, v___x_2550_);
if (v___x_2551_ == 0)
{
uint8_t v___x_2552_; uint8_t v___x_2553_;
v___x_2552_ = 4;
v___x_2553_ = lean_uint8_dec_eq(v___y_2549_, v___x_2552_);
if (v___x_2553_ == 0)
{
uint8_t v___x_2554_; uint8_t v___x_2555_;
v___x_2554_ = 2;
v___x_2555_ = lean_uint8_dec_le(v___y_2549_, v___x_2554_);
if (v___x_2555_ == 0)
{
uint8_t v___x_2556_; uint8_t v___x_2557_;
v___x_2556_ = 7;
v___x_2557_ = lean_uint8_dec_eq(v___y_2549_, v___x_2556_);
if (v___x_2557_ == 0)
{
uint8_t v___x_2558_; uint8_t v___x_2559_;
v___x_2558_ = 5;
v___x_2559_ = lean_uint8_dec_eq(v___y_2549_, v___x_2558_);
if (v___x_2559_ == 0)
{
uint8_t v___x_2560_; uint8_t v___x_2561_;
v___x_2560_ = 6;
v___x_2561_ = lean_uint8_dec_eq(v___y_2549_, v___x_2560_);
if (v___x_2561_ == 0)
{
return v___x_2550_;
}
else
{
uint8_t v___x_2562_; uint8_t v___x_2563_;
v___x_2562_ = 11;
v___x_2563_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2562_);
if (v___x_2563_ == 0)
{
uint8_t v___x_2564_; uint8_t v___x_2565_;
v___x_2564_ = 12;
v___x_2565_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2564_);
if (v___x_2565_ == 0)
{
uint8_t v___x_2566_; uint8_t v___x_2567_;
v___x_2566_ = 16;
v___x_2567_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2566_);
if (v___x_2567_ == 0)
{
uint8_t v___x_2568_; uint8_t v___x_2569_;
v___x_2568_ = 17;
v___x_2569_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2568_);
if (v___x_2569_ == 0)
{
uint8_t v___x_2570_; uint8_t v___x_2571_;
v___x_2570_ = 20;
v___x_2571_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2570_);
if (v___x_2571_ == 0)
{
uint8_t v___x_2572_; uint8_t v___x_2573_;
v___x_2572_ = 22;
v___x_2573_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2572_);
if (v___x_2573_ == 0)
{
uint8_t v___x_2574_; uint8_t v___x_2575_;
v___x_2574_ = 24;
v___x_2575_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2574_);
if (v___x_2575_ == 0)
{
uint8_t v___x_2576_; uint8_t v___x_2577_;
v___x_2576_ = 25;
v___x_2577_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2576_);
if (v___x_2577_ == 0)
{
uint8_t v___x_2578_; uint8_t v___x_2579_;
v___x_2578_ = 26;
v___x_2579_ = lean_uint8_dec_eq(v_stateId_2547_, v___x_2578_);
if (v___x_2579_ == 0)
{
return v___x_2550_;
}
else
{
return v___x_2554_;
}
}
else
{
return v___x_2554_;
}
}
else
{
return v___x_2554_;
}
}
else
{
return v___x_2554_;
}
}
else
{
return v___x_2554_;
}
}
else
{
return v___x_2554_;
}
}
else
{
return v___x_2554_;
}
}
else
{
return v___x_2554_;
}
}
else
{
return v___x_2554_;
}
}
}
else
{
return v___x_2554_;
}
}
else
{
return v___x_2554_;
}
}
else
{
uint8_t v___x_2580_;
v___x_2580_ = 1;
return v___x_2580_;
}
}
else
{
uint8_t v___x_2581_;
v___x_2581_ = 0;
return v___x_2581_;
}
}
else
{
uint8_t v___x_2582_;
v___x_2582_ = 0;
return v___x_2582_;
}
}
}
}

LEAN_EXPORT uint32_t orb_connection_issue_classify(uint8_t v_isUnreachable_2614_, uint8_t v_isUsingDefault_2615_, uint8_t v_isPrivateAddr_2616_, uint8_t v_defaultReachable_2617_, uint8_t v_hasExternalProxy_2618_){
_start:
{
uint32_t v___y_2620_; uint32_t v___y_2621_; uint32_t v___y_2622_; uint32_t v___y_2623_; uint8_t v___x_2631_; uint32_t v___y_2633_; uint32_t v___y_2634_; uint8_t v___y_2642_; uint32_t v___y_2643_; uint32_t v___y_2644_; uint32_t v___y_2655_; uint8_t v___y_2656_; uint8_t v___x_2658_;
v___x_2631_ = 1;
v___x_2658_ = lean_uint8_dec_eq(v_isUnreachable_2614_, v___x_2631_);
if (v___x_2658_ == 0)
{
uint32_t v___x_2659_;
v___x_2659_ = 0;
return v___x_2659_;
}
else
{
uint8_t v___x_2660_; uint8_t v___x_2661_; uint8_t v___x_2662_; uint32_t v___y_2664_;
v___x_2660_ = 0;
v___x_2661_ = 0;
v___x_2662_ = lean_uint8_dec_eq(v_isUsingDefault_2615_, v___x_2661_);
if (v___x_2662_ == 0)
{
uint32_t v___x_2667_;
v___x_2667_ = 0;
v___y_2664_ = v___x_2667_;
goto v___jp_2663_;
}
else
{
uint32_t v___x_2668_;
v___x_2668_ = 256;
v___y_2664_ = v___x_2668_;
goto v___jp_2663_;
}
v___jp_2663_:
{
if (v___x_2662_ == 0)
{
v___y_2655_ = v___y_2664_;
v___y_2656_ = v___x_2660_;
goto v___jp_2654_;
}
else
{
uint8_t v___x_2665_;
v___x_2665_ = lean_uint8_dec_eq(v_isPrivateAddr_2616_, v___x_2631_);
if (v___x_2665_ == 0)
{
v___y_2655_ = v___y_2664_;
v___y_2656_ = v___x_2665_;
goto v___jp_2654_;
}
else
{
uint32_t v___x_2666_;
v___x_2666_ = 16777216;
v___y_2642_ = v___x_2665_;
v___y_2643_ = v___y_2664_;
v___y_2644_ = v___x_2666_;
goto v___jp_2641_;
}
}
}
}
v___jp_2619_:
{
uint32_t v___x_2624_; uint32_t v___x_2625_; uint32_t v___x_2626_; uint32_t v___x_2627_; uint32_t v___x_2628_; uint32_t v___x_2629_; uint32_t v___x_2630_;
v___x_2624_ = 1;
v___x_2625_ = lean_uint32_lor(v___x_2624_, v___y_2622_);
v___x_2626_ = lean_uint32_lor(v___x_2625_, v___y_2621_);
v___x_2627_ = lean_uint32_lor(v___x_2626_, v___y_2620_);
v___x_2628_ = 28;
v___x_2629_ = lean_uint32_shift_left(v___y_2623_, v___x_2628_);
v___x_2630_ = lean_uint32_lor(v___x_2627_, v___x_2629_);
return v___x_2630_;
}
v___jp_2632_:
{
uint32_t v___x_2635_; uint8_t v___x_2636_;
v___x_2635_ = 0;
v___x_2636_ = lean_uint8_dec_eq(v_isPrivateAddr_2616_, v___x_2631_);
if (v___x_2636_ == 0)
{
uint8_t v___x_2637_;
v___x_2637_ = lean_uint8_dec_eq(v_isUsingDefault_2615_, v___x_2631_);
if (v___x_2637_ == 0)
{
uint32_t v___x_2638_;
v___x_2638_ = 5;
v___y_2620_ = v___y_2633_;
v___y_2621_ = v___x_2635_;
v___y_2622_ = v___y_2634_;
v___y_2623_ = v___x_2638_;
goto v___jp_2619_;
}
else
{
uint32_t v___x_2639_;
v___x_2639_ = 4;
v___y_2620_ = v___y_2633_;
v___y_2621_ = v___x_2635_;
v___y_2622_ = v___y_2634_;
v___y_2623_ = v___x_2639_;
goto v___jp_2619_;
}
}
else
{
uint32_t v___x_2640_;
v___x_2640_ = 3;
v___y_2620_ = v___y_2633_;
v___y_2621_ = v___x_2635_;
v___y_2622_ = v___y_2634_;
v___y_2623_ = v___x_2640_;
goto v___jp_2619_;
}
}
v___jp_2641_:
{
uint8_t v___x_2645_;
v___x_2645_ = lean_uint8_dec_eq(v_hasExternalProxy_2618_, v___x_2631_);
if (v___x_2645_ == 0)
{
if (v___y_2642_ == 0)
{
v___y_2633_ = v___y_2644_;
v___y_2634_ = v___y_2643_;
goto v___jp_2632_;
}
else
{
uint8_t v___x_2646_;
v___x_2646_ = lean_uint8_dec_eq(v_defaultReachable_2617_, v___x_2631_);
if (v___x_2646_ == 0)
{
v___y_2633_ = v___y_2644_;
v___y_2634_ = v___y_2643_;
goto v___jp_2632_;
}
else
{
uint32_t v___x_2647_; uint32_t v___x_2648_;
v___x_2647_ = 65536;
v___x_2648_ = 2;
v___y_2620_ = v___y_2644_;
v___y_2621_ = v___x_2647_;
v___y_2622_ = v___y_2643_;
v___y_2623_ = v___x_2648_;
goto v___jp_2619_;
}
}
}
else
{
uint32_t v___x_2649_; uint32_t v___x_2650_; uint32_t v___x_2651_; uint32_t v___x_2652_; uint32_t v___x_2653_;
v___x_2649_ = 1;
v___x_2650_ = lean_uint32_lor(v___x_2649_, v___y_2643_);
v___x_2651_ = lean_uint32_lor(v___x_2650_, v___y_2644_);
v___x_2652_ = 268435456;
v___x_2653_ = lean_uint32_lor(v___x_2651_, v___x_2652_);
return v___x_2653_;
}
}
v___jp_2654_:
{
uint32_t v___x_2657_;
v___x_2657_ = 0;
v___y_2642_ = v___y_2656_;
v___y_2643_ = v___y_2655_;
v___y_2644_ = v___x_2657_;
goto v___jp_2641_;
}
}
}

LEAN_EXPORT uint64_t orb_worked_duration_bucket(uint64_t v_seconds_2681_){
_start:
{
uint64_t v___x_2682_; uint8_t v___x_2683_;
v___x_2682_ = 60ULL;
v___x_2683_ = lean_uint64_dec_lt(v_seconds_2681_, v___x_2682_);
if (v___x_2683_ == 0)
{
uint64_t v___x_2684_; uint8_t v___x_2685_;
v___x_2684_ = 3600ULL;
v___x_2685_ = lean_uint64_dec_lt(v_seconds_2681_, v___x_2684_);
if (v___x_2685_ == 0)
{
uint64_t v___x_2686_; uint8_t v___x_2687_;
v___x_2686_ = 86400ULL;
v___x_2687_ = lean_uint64_dec_lt(v_seconds_2681_, v___x_2686_);
if (v___x_2687_ == 0)
{
uint64_t v_totalH_2688_; uint64_t v___x_2689_; uint64_t v___y_2691_; uint64_t v___x_2700_; uint64_t v___x_2701_; uint8_t v___x_2702_;
v_totalH_2688_ = lean_uint64_div(v_seconds_2681_, v___x_2684_);
v___x_2689_ = 24ULL;
v___x_2700_ = lean_uint64_div(v_totalH_2688_, v___x_2689_);
v___x_2701_ = 4294967295ULL;
v___x_2702_ = lean_uint64_dec_le(v___x_2700_, v___x_2701_);
if (v___x_2702_ == 0)
{
v___y_2691_ = v___x_2701_;
goto v___jp_2690_;
}
else
{
v___y_2691_ = v___x_2700_;
goto v___jp_2690_;
}
v___jp_2690_:
{
uint64_t v_remH_2692_; uint64_t v___x_2693_; uint64_t v___x_2694_; uint64_t v___x_2695_; uint64_t v___x_2696_; uint64_t v___x_2697_; uint64_t v___x_2698_; uint64_t v___x_2699_;
v_remH_2692_ = lean_uint64_mod(v_totalH_2688_, v___x_2689_);
v___x_2693_ = 3ULL;
v___x_2694_ = 8ULL;
v___x_2695_ = lean_uint64_shift_left(v_remH_2692_, v___x_2694_);
v___x_2696_ = lean_uint64_lor(v___x_2693_, v___x_2695_);
v___x_2697_ = 32ULL;
v___x_2698_ = lean_uint64_shift_left(v___y_2691_, v___x_2697_);
v___x_2699_ = lean_uint64_lor(v___x_2696_, v___x_2698_);
return v___x_2699_;
}
}
else
{
uint64_t v_totalM_2703_; uint64_t v_h_2704_; uint64_t v_remM_2705_; uint64_t v___x_2706_; uint64_t v___x_2707_; uint64_t v___x_2708_; uint64_t v___x_2709_; uint64_t v___x_2710_; uint64_t v___x_2711_; uint64_t v___x_2712_;
v_totalM_2703_ = lean_uint64_div(v_seconds_2681_, v___x_2682_);
v_h_2704_ = lean_uint64_div(v_totalM_2703_, v___x_2682_);
v_remM_2705_ = lean_uint64_mod(v_totalM_2703_, v___x_2682_);
v___x_2706_ = 2ULL;
v___x_2707_ = 8ULL;
v___x_2708_ = lean_uint64_shift_left(v_remM_2705_, v___x_2707_);
v___x_2709_ = lean_uint64_lor(v___x_2706_, v___x_2708_);
v___x_2710_ = 32ULL;
v___x_2711_ = lean_uint64_shift_left(v_h_2704_, v___x_2710_);
v___x_2712_ = lean_uint64_lor(v___x_2709_, v___x_2711_);
return v___x_2712_;
}
}
else
{
uint64_t v_m_2713_; uint64_t v_rem_2714_; uint64_t v___x_2715_; uint64_t v___x_2716_; uint64_t v___x_2717_; uint64_t v___x_2718_; uint64_t v___x_2719_; uint64_t v___x_2720_; uint64_t v___x_2721_;
v_m_2713_ = lean_uint64_div(v_seconds_2681_, v___x_2682_);
v_rem_2714_ = lean_uint64_mod(v_seconds_2681_, v___x_2682_);
v___x_2715_ = 1ULL;
v___x_2716_ = 8ULL;
v___x_2717_ = lean_uint64_shift_left(v_rem_2714_, v___x_2716_);
v___x_2718_ = lean_uint64_lor(v___x_2715_, v___x_2717_);
v___x_2719_ = 32ULL;
v___x_2720_ = lean_uint64_shift_left(v_m_2713_, v___x_2719_);
v___x_2721_ = lean_uint64_lor(v___x_2718_, v___x_2720_);
return v___x_2721_;
}
}
else
{
uint64_t v___x_2722_; uint64_t v___x_2723_;
v___x_2722_ = 32ULL;
v___x_2723_ = lean_uint64_shift_left(v_seconds_2681_, v___x_2722_);
return v___x_2723_;
}
}
}

LEAN_EXPORT uint32_t orb_turn_outcome_step(uint8_t v_prevOutcome_2728_, uint8_t v_prevFailed_2729_, uint8_t v_eventKind_2730_, uint8_t v_isNarration_2731_, uint8_t v_isSuccessFalse_2732_, uint8_t v_isTextNonEmpty_2733_){
_start:
{
uint8_t v___x_2734_; uint8_t v___x_2735_;
v___x_2734_ = 0;
v___x_2735_ = lean_uint8_dec_eq(v_eventKind_2730_, v___x_2734_);
if (v___x_2735_ == 0)
{
uint8_t v___x_2736_; uint32_t v___y_2738_; uint32_t v___y_2743_; uint32_t v___y_2752_; uint8_t v___x_2756_;
v___x_2736_ = 1;
v___x_2756_ = lean_uint8_dec_eq(v_eventKind_2730_, v___x_2736_);
if (v___x_2756_ == 0)
{
uint8_t v___x_2757_; uint8_t v___x_2758_;
v___x_2757_ = 2;
v___x_2758_ = lean_uint8_dec_eq(v_eventKind_2730_, v___x_2757_);
if (v___x_2758_ == 0)
{
uint8_t v___x_2759_;
v___x_2759_ = lean_uint8_dec_eq(v_prevOutcome_2728_, v___x_2736_);
if (v___x_2759_ == 0)
{
uint32_t v___x_2760_;
v___x_2760_ = 0;
v___y_2752_ = v___x_2760_;
goto v___jp_2751_;
}
else
{
uint32_t v___x_2761_;
v___x_2761_ = 1;
v___y_2752_ = v___x_2761_;
goto v___jp_2751_;
}
}
else
{
uint8_t v___x_2762_;
v___x_2762_ = lean_uint8_dec_eq(v_isNarration_2731_, v___x_2736_);
if (v___x_2762_ == 0)
{
uint8_t v___x_2763_;
v___x_2763_ = lean_uint8_dec_eq(v_isSuccessFalse_2732_, v___x_2736_);
if (v___x_2763_ == 0)
{
uint8_t v___x_2764_;
v___x_2764_ = lean_uint8_dec_eq(v_prevFailed_2729_, v___x_2734_);
if (v___x_2764_ == 0)
{
goto v___jp_2747_;
}
else
{
uint8_t v___x_2765_;
v___x_2765_ = lean_uint8_dec_eq(v_isTextNonEmpty_2733_, v___x_2736_);
if (v___x_2765_ == 0)
{
goto v___jp_2747_;
}
else
{
uint32_t v___x_2766_;
v___x_2766_ = 1;
return v___x_2766_;
}
}
}
else
{
uint32_t v___x_2767_;
v___x_2767_ = 256;
return v___x_2767_;
}
}
else
{
uint8_t v___x_2768_;
v___x_2768_ = lean_uint8_dec_eq(v_prevOutcome_2728_, v___x_2736_);
if (v___x_2768_ == 0)
{
uint32_t v___x_2769_;
v___x_2769_ = 0;
v___y_2738_ = v___x_2769_;
goto v___jp_2737_;
}
else
{
uint32_t v___x_2770_;
v___x_2770_ = 1;
v___y_2738_ = v___x_2770_;
goto v___jp_2737_;
}
}
}
}
else
{
uint32_t v___x_2771_;
v___x_2771_ = 0;
return v___x_2771_;
}
v___jp_2737_:
{
uint8_t v___x_2739_;
v___x_2739_ = lean_uint8_dec_eq(v_prevFailed_2729_, v___x_2736_);
if (v___x_2739_ == 0)
{
return v___y_2738_;
}
else
{
uint32_t v___x_2740_; uint32_t v___x_2741_;
v___x_2740_ = 256;
v___x_2741_ = lean_uint32_lor(v___y_2738_, v___x_2740_);
return v___x_2741_;
}
}
v___jp_2742_:
{
uint8_t v___x_2744_;
v___x_2744_ = lean_uint8_dec_eq(v_prevFailed_2729_, v___x_2736_);
if (v___x_2744_ == 0)
{
return v___y_2743_;
}
else
{
uint32_t v___x_2745_; uint32_t v___x_2746_;
v___x_2745_ = 256;
v___x_2746_ = lean_uint32_lor(v___y_2743_, v___x_2745_);
return v___x_2746_;
}
}
v___jp_2747_:
{
uint8_t v___x_2748_;
v___x_2748_ = lean_uint8_dec_eq(v_prevOutcome_2728_, v___x_2736_);
if (v___x_2748_ == 0)
{
uint32_t v___x_2749_;
v___x_2749_ = 0;
v___y_2743_ = v___x_2749_;
goto v___jp_2742_;
}
else
{
uint32_t v___x_2750_;
v___x_2750_ = 1;
v___y_2743_ = v___x_2750_;
goto v___jp_2742_;
}
}
v___jp_2751_:
{
uint8_t v___x_2753_;
v___x_2753_ = lean_uint8_dec_eq(v_prevFailed_2729_, v___x_2736_);
if (v___x_2753_ == 0)
{
return v___y_2752_;
}
else
{
uint32_t v___x_2754_; uint32_t v___x_2755_;
v___x_2754_ = 256;
v___x_2755_ = lean_uint32_lor(v___y_2752_, v___x_2754_);
return v___x_2755_;
}
}
}
else
{
uint32_t v___x_2772_;
v___x_2772_ = 0;
return v___x_2772_;
}
}
}

LEAN_EXPORT uint8_t orb_numeric_cell_scan(uint8_t v_nonEmpty_2787_, uint8_t v_hasLeadingDigitOrSign_2788_, uint8_t v_hasDigit_2789_, uint8_t v_allAllowedChars_2790_){
_start:
{
uint8_t v___x_2791_; uint8_t v___x_2792_;
v___x_2791_ = 1;
v___x_2792_ = lean_uint8_dec_eq(v_nonEmpty_2787_, v___x_2791_);
if (v___x_2792_ == 0)
{
uint8_t v___x_2793_;
v___x_2793_ = 0;
return v___x_2793_;
}
else
{
uint8_t v___x_2794_;
v___x_2794_ = lean_uint8_dec_eq(v_hasLeadingDigitOrSign_2788_, v___x_2791_);
if (v___x_2794_ == 0)
{
uint8_t v___x_2795_;
v___x_2795_ = 0;
return v___x_2795_;
}
else
{
uint8_t v___x_2796_;
v___x_2796_ = lean_uint8_dec_eq(v_hasDigit_2789_, v___x_2791_);
if (v___x_2796_ == 0)
{
uint8_t v___x_2797_;
v___x_2797_ = 0;
return v___x_2797_;
}
else
{
uint8_t v___x_2798_;
v___x_2798_ = lean_uint8_dec_eq(v_allAllowedChars_2790_, v___x_2791_);
if (v___x_2798_ == 0)
{
uint8_t v___x_2799_;
v___x_2799_ = 0;
return v___x_2799_;
}
else
{
return v___x_2791_;
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_file_ref_line_span(uint32_t v_startLine_2810_, uint32_t v_endLine_2811_, uint32_t v_totalLines_2812_){
_start:
{
uint32_t v___x_2813_; uint8_t v___x_2822_;
v___x_2813_ = 1;
v___x_2822_ = lean_uint32_dec_le(v___x_2813_, v_startLine_2810_);
if (v___x_2822_ == 0)
{
uint64_t v___x_2823_;
v___x_2823_ = 0ULL;
return v___x_2823_;
}
else
{
uint8_t v___x_2824_;
v___x_2824_ = lean_uint32_dec_le(v_startLine_2810_, v_endLine_2811_);
if (v___x_2824_ == 0)
{
uint64_t v___x_2825_;
v___x_2825_ = 0ULL;
return v___x_2825_;
}
else
{
uint32_t v___x_2826_; uint8_t v___x_2827_;
v___x_2826_ = 0;
v___x_2827_ = lean_uint32_dec_eq(v_totalLines_2812_, v___x_2826_);
if (v___x_2827_ == 0)
{
uint8_t v___x_2828_;
v___x_2828_ = lean_uint32_dec_le(v_endLine_2811_, v_totalLines_2812_);
if (v___x_2828_ == 0)
{
uint64_t v___x_2829_;
v___x_2829_ = 0ULL;
return v___x_2829_;
}
else
{
goto v___jp_2814_;
}
}
else
{
goto v___jp_2814_;
}
}
}
v___jp_2814_:
{
uint32_t v___x_2815_; uint32_t v_count_2816_; uint64_t v___x_2817_; uint64_t v___x_2818_; uint64_t v___x_2819_; uint64_t v___x_2820_; uint64_t v___x_2821_;
v___x_2815_ = lean_uint32_sub(v_endLine_2811_, v_startLine_2810_);
v_count_2816_ = lean_uint32_add(v___x_2815_, v___x_2813_);
v___x_2817_ = 1ULL;
v___x_2818_ = lean_uint32_to_uint64(v_count_2816_);
v___x_2819_ = 32ULL;
v___x_2820_ = lean_uint64_shift_left(v___x_2818_, v___x_2819_);
v___x_2821_ = lean_uint64_lor(v___x_2817_, v___x_2820_);
return v___x_2821_;
}
}
}

LEAN_EXPORT uint32_t orb_machine_action_admitted(uint8_t v_stateKind_2838_, uint8_t v_isBusy_2839_, uint8_t v_isMuted_2840_){
_start:
{
uint32_t v___y_2842_; uint32_t v___y_2843_; uint32_t v___y_2844_; uint32_t v___y_2845_; uint32_t v___y_2846_; uint32_t v___y_2852_; uint32_t v___y_2853_; uint32_t v___y_2854_; uint32_t v___y_2855_; uint32_t v___y_2858_; uint32_t v___y_2859_; uint8_t v___y_2860_; uint32_t v___y_2861_; uint32_t v___y_2868_; uint8_t v___y_2869_; uint32_t v___y_2870_; uint8_t v___y_2873_; uint32_t v___y_2874_; uint8_t v___y_2881_; uint8_t v___x_2886_; uint8_t v___x_2887_;
v___x_2886_ = 0;
v___x_2887_ = lean_uint8_dec_eq(v_isBusy_2839_, v___x_2886_);
if (v___x_2887_ == 0)
{
v___y_2881_ = v___x_2887_;
goto v___jp_2880_;
}
else
{
uint8_t v___x_2888_;
v___x_2888_ = lean_uint8_dec_eq(v_isMuted_2840_, v___x_2886_);
v___y_2881_ = v___x_2888_;
goto v___jp_2880_;
}
v___jp_2841_:
{
uint32_t v___x_2847_; uint32_t v___x_2848_; uint32_t v___x_2849_; uint32_t v___x_2850_;
v___x_2847_ = lean_uint32_lor(v___y_2843_, v___y_2844_);
v___x_2848_ = lean_uint32_lor(v___x_2847_, v___y_2842_);
v___x_2849_ = lean_uint32_lor(v___x_2848_, v___y_2845_);
v___x_2850_ = lean_uint32_lor(v___x_2849_, v___y_2846_);
return v___x_2850_;
}
v___jp_2851_:
{
uint32_t v___x_2856_;
v___x_2856_ = 0;
v___y_2842_ = v___y_2852_;
v___y_2843_ = v___y_2853_;
v___y_2844_ = v___y_2854_;
v___y_2845_ = v___y_2855_;
v___y_2846_ = v___x_2856_;
goto v___jp_2841_;
}
v___jp_2857_:
{
uint8_t v___x_2862_; uint8_t v___x_2863_;
v___x_2862_ = 6;
v___x_2863_ = lean_uint8_dec_eq(v_stateKind_2838_, v___x_2862_);
if (v___x_2863_ == 0)
{
uint32_t v___x_2864_;
v___x_2864_ = 0;
v___y_2852_ = v___y_2861_;
v___y_2853_ = v___y_2858_;
v___y_2854_ = v___y_2859_;
v___y_2855_ = v___x_2864_;
goto v___jp_2851_;
}
else
{
uint32_t v___x_2865_;
v___x_2865_ = 16777216;
if (v___y_2860_ == 0)
{
v___y_2852_ = v___y_2861_;
v___y_2853_ = v___y_2858_;
v___y_2854_ = v___y_2859_;
v___y_2855_ = v___x_2865_;
goto v___jp_2851_;
}
else
{
uint32_t v___x_2866_;
v___x_2866_ = 33554432;
v___y_2842_ = v___y_2861_;
v___y_2843_ = v___y_2858_;
v___y_2844_ = v___y_2859_;
v___y_2845_ = v___x_2865_;
v___y_2846_ = v___x_2866_;
goto v___jp_2841_;
}
}
}
v___jp_2867_:
{
uint32_t v___x_2871_;
v___x_2871_ = 65536;
v___y_2858_ = v___y_2868_;
v___y_2859_ = v___y_2870_;
v___y_2860_ = v___y_2869_;
v___y_2861_ = v___x_2871_;
goto v___jp_2857_;
}
v___jp_2872_:
{
uint8_t v___x_2875_; uint8_t v___x_2876_;
v___x_2875_ = 2;
v___x_2876_ = lean_uint8_dec_le(v_stateKind_2838_, v___x_2875_);
if (v___x_2876_ == 0)
{
uint32_t v___x_2877_;
v___x_2877_ = 0;
v___y_2858_ = v___y_2874_;
v___y_2859_ = v___x_2877_;
v___y_2860_ = v___y_2873_;
v___y_2861_ = v___x_2877_;
goto v___jp_2857_;
}
else
{
if (v___y_2873_ == 0)
{
uint32_t v___x_2878_;
v___x_2878_ = 0;
v___y_2868_ = v___y_2874_;
v___y_2869_ = v___y_2873_;
v___y_2870_ = v___x_2878_;
goto v___jp_2867_;
}
else
{
uint32_t v___x_2879_;
v___x_2879_ = 256;
v___y_2868_ = v___y_2874_;
v___y_2869_ = v___y_2873_;
v___y_2870_ = v___x_2879_;
goto v___jp_2867_;
}
}
}
v___jp_2880_:
{
uint8_t v___x_2882_; uint8_t v___x_2883_;
v___x_2882_ = 3;
v___x_2883_ = lean_uint8_dec_le(v_stateKind_2838_, v___x_2882_);
if (v___x_2883_ == 0)
{
uint32_t v___x_2884_;
v___x_2884_ = 0;
v___y_2873_ = v___y_2881_;
v___y_2874_ = v___x_2884_;
goto v___jp_2872_;
}
else
{
uint32_t v___x_2885_;
v___x_2885_ = 1;
v___y_2873_ = v___y_2881_;
v___y_2874_ = v___x_2885_;
goto v___jp_2872_;
}
}
}
}

LEAN_EXPORT uint32_t orb_send_flow_step(uint8_t v_isBusy_2897_, uint8_t v_hasNonEmptyText_2898_, uint8_t v_canQueue_2899_, uint8_t v_awaitingAck_2900_, uint8_t v_isDraining_2901_, uint8_t v_pendingCount_2902_, uint32_t v_httpStatus_2903_){
_start:
{
uint32_t v___y_2905_; uint32_t v___y_2906_; uint32_t v___y_2907_; uint32_t v___y_2913_; uint32_t v___y_2914_; uint32_t v___y_2917_; uint32_t v___y_2918_; uint32_t v___y_2928_; uint32_t v___y_2929_; uint32_t v___y_2936_; uint8_t v___x_2938_; uint32_t v___y_2940_; uint8_t v___x_2945_;
v___x_2938_ = 0;
v___x_2945_ = lean_uint8_dec_eq(v_hasNonEmptyText_2898_, v___x_2938_);
if (v___x_2945_ == 0)
{
uint8_t v___x_2946_;
v___x_2946_ = lean_uint8_dec_eq(v_isBusy_2897_, v___x_2938_);
if (v___x_2946_ == 0)
{
uint8_t v___x_2947_; uint8_t v___x_2948_;
v___x_2947_ = 1;
v___x_2948_ = lean_uint8_dec_eq(v_canQueue_2899_, v___x_2947_);
if (v___x_2948_ == 0)
{
uint32_t v___x_2949_;
v___x_2949_ = 0;
v___y_2940_ = v___x_2949_;
goto v___jp_2939_;
}
else
{
uint32_t v___x_2950_;
v___x_2950_ = 2;
v___y_2940_ = v___x_2950_;
goto v___jp_2939_;
}
}
else
{
uint32_t v___x_2951_;
v___x_2951_ = 1;
v___y_2940_ = v___x_2951_;
goto v___jp_2939_;
}
}
else
{
uint32_t v___x_2952_;
v___x_2952_ = 0;
v___y_2940_ = v___x_2952_;
goto v___jp_2939_;
}
v___jp_2904_:
{
uint32_t v___x_2908_; uint32_t v___x_2909_; uint32_t v___x_2910_; uint32_t v___x_2911_;
v___x_2908_ = lean_uint32_lor(v___y_2906_, v___y_2905_);
v___x_2909_ = 16;
v___x_2910_ = lean_uint32_shift_left(v___y_2907_, v___x_2909_);
v___x_2911_ = lean_uint32_lor(v___x_2908_, v___x_2910_);
return v___x_2911_;
}
v___jp_2912_:
{
uint32_t v___x_2915_;
v___x_2915_ = 2;
v___y_2905_ = v___y_2913_;
v___y_2906_ = v___y_2914_;
v___y_2907_ = v___x_2915_;
goto v___jp_2904_;
}
v___jp_2916_:
{
uint32_t v___x_2919_; uint8_t v___x_2920_;
v___x_2919_ = 404;
v___x_2920_ = lean_uint32_dec_eq(v_httpStatus_2903_, v___x_2919_);
if (v___x_2920_ == 0)
{
uint32_t v___x_2921_; uint8_t v___x_2922_;
v___x_2921_ = 405;
v___x_2922_ = lean_uint32_dec_eq(v_httpStatus_2903_, v___x_2921_);
if (v___x_2922_ == 0)
{
uint32_t v___x_2923_; uint8_t v___x_2924_;
v___x_2923_ = 409;
v___x_2924_ = lean_uint32_dec_eq(v_httpStatus_2903_, v___x_2923_);
if (v___x_2924_ == 0)
{
uint32_t v___x_2925_;
v___x_2925_ = 0;
v___y_2905_ = v___y_2917_;
v___y_2906_ = v___y_2918_;
v___y_2907_ = v___x_2925_;
goto v___jp_2904_;
}
else
{
uint32_t v___x_2926_;
v___x_2926_ = 3;
v___y_2905_ = v___y_2917_;
v___y_2906_ = v___y_2918_;
v___y_2907_ = v___x_2926_;
goto v___jp_2904_;
}
}
else
{
v___y_2913_ = v___y_2917_;
v___y_2914_ = v___y_2918_;
goto v___jp_2912_;
}
}
else
{
v___y_2913_ = v___y_2917_;
v___y_2914_ = v___y_2918_;
goto v___jp_2912_;
}
}
v___jp_2927_:
{
uint32_t v___x_2930_; uint8_t v___x_2931_;
v___x_2930_ = 200;
v___x_2931_ = lean_uint32_dec_le(v___x_2930_, v_httpStatus_2903_);
if (v___x_2931_ == 0)
{
v___y_2917_ = v___y_2929_;
v___y_2918_ = v___y_2928_;
goto v___jp_2916_;
}
else
{
uint32_t v___x_2932_; uint8_t v___x_2933_;
v___x_2932_ = 300;
v___x_2933_ = lean_uint32_dec_lt(v_httpStatus_2903_, v___x_2932_);
if (v___x_2933_ == 0)
{
v___y_2917_ = v___y_2929_;
v___y_2918_ = v___y_2928_;
goto v___jp_2916_;
}
else
{
uint32_t v___x_2934_;
v___x_2934_ = 1;
v___y_2905_ = v___y_2929_;
v___y_2906_ = v___y_2928_;
v___y_2907_ = v___x_2934_;
goto v___jp_2904_;
}
}
}
v___jp_2935_:
{
uint32_t v___x_2937_;
v___x_2937_ = 0;
v___y_2928_ = v___y_2936_;
v___y_2929_ = v___x_2937_;
goto v___jp_2927_;
}
v___jp_2939_:
{
uint8_t v___x_2941_;
v___x_2941_ = lean_uint8_dec_lt(v___x_2938_, v_pendingCount_2902_);
if (v___x_2941_ == 0)
{
v___y_2936_ = v___y_2940_;
goto v___jp_2935_;
}
else
{
uint8_t v___x_2942_;
v___x_2942_ = lean_uint8_dec_eq(v_awaitingAck_2900_, v___x_2938_);
if (v___x_2942_ == 0)
{
v___y_2936_ = v___y_2940_;
goto v___jp_2935_;
}
else
{
uint8_t v___x_2943_;
v___x_2943_ = lean_uint8_dec_eq(v_isDraining_2901_, v___x_2938_);
if (v___x_2943_ == 0)
{
v___y_2936_ = v___y_2940_;
goto v___jp_2935_;
}
else
{
uint32_t v___x_2944_;
v___x_2944_ = 256;
v___y_2928_ = v___y_2940_;
v___y_2929_ = v___x_2944_;
goto v___jp_2927_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_wire_validate_frame(uint32_t v_magic_2969_, uint32_t v_abiVersion_2970_, uint32_t v_schemaId_2971_, uint32_t v_expectedSchemaId_2972_, uint32_t v_totalLen_2973_, uint32_t v_payloadLen_2974_, uint32_t v_arenaOff_2975_, uint32_t v_arenaLen_2976_, uint32_t v_maxBudgetBytes_2977_, uint32_t v_outCap_2978_, uint32_t v_requiredOutBytes_2979_){
_start:
{
uint32_t v___x_2980_; uint8_t v___x_2981_;
v___x_2980_ = 1330790999;
v___x_2981_ = lean_uint32_dec_eq(v_magic_2969_, v___x_2980_);
if (v___x_2981_ == 0)
{
uint8_t v___x_2982_;
v___x_2982_ = 1;
return v___x_2982_;
}
else
{
uint32_t v___x_2983_; uint8_t v___x_2984_;
v___x_2983_ = 1;
v___x_2984_ = lean_uint32_dec_eq(v_abiVersion_2970_, v___x_2983_);
if (v___x_2984_ == 0)
{
uint8_t v___x_2985_;
v___x_2985_ = 1;
return v___x_2985_;
}
else
{
uint8_t v___x_2986_;
v___x_2986_ = lean_uint32_dec_eq(v_schemaId_2971_, v_expectedSchemaId_2972_);
if (v___x_2986_ == 0)
{
uint8_t v___x_2987_;
v___x_2987_ = 2;
return v___x_2987_;
}
else
{
uint32_t v___x_2988_; uint8_t v___x_2989_;
v___x_2988_ = 24;
v___x_2989_ = lean_uint32_dec_le(v___x_2988_, v_totalLen_2973_);
if (v___x_2989_ == 0)
{
uint8_t v___x_2990_;
v___x_2990_ = 3;
return v___x_2990_;
}
else
{
uint8_t v___x_2991_;
v___x_2991_ = lean_uint32_dec_le(v_totalLen_2973_, v_maxBudgetBytes_2977_);
if (v___x_2991_ == 0)
{
uint8_t v___x_2992_;
v___x_2992_ = 4;
return v___x_2992_;
}
else
{
uint32_t v___x_2993_; uint8_t v___x_2994_;
v___x_2993_ = lean_uint32_sub(v_totalLen_2973_, v___x_2988_);
v___x_2994_ = lean_uint32_dec_le(v_payloadLen_2974_, v___x_2993_);
if (v___x_2994_ == 0)
{
uint8_t v___x_2995_;
v___x_2995_ = 3;
return v___x_2995_;
}
else
{
uint8_t v___x_2996_;
v___x_2996_ = lean_uint32_dec_le(v_arenaOff_2975_, v_payloadLen_2974_);
if (v___x_2996_ == 0)
{
uint8_t v___x_2997_;
v___x_2997_ = 3;
return v___x_2997_;
}
else
{
uint32_t v___x_2998_; uint8_t v___x_2999_;
v___x_2998_ = lean_uint32_sub(v_payloadLen_2974_, v_arenaOff_2975_);
v___x_2999_ = lean_uint32_dec_le(v_arenaLen_2976_, v___x_2998_);
if (v___x_2999_ == 0)
{
uint8_t v___x_3000_;
v___x_3000_ = 3;
return v___x_3000_;
}
else
{
uint8_t v___x_3001_;
v___x_3001_ = lean_uint32_dec_le(v_requiredOutBytes_2979_, v_outCap_2978_);
if (v___x_3001_ == 0)
{
uint8_t v___x_3002_;
v___x_3002_ = 5;
return v___x_3002_;
}
else
{
uint8_t v___x_3003_;
v___x_3003_ = 0;
return v___x_3003_;
}
}
}
}
}
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_wire_pack_record(uint8_t v_tag_3028_, uint8_t v_flags_3029_, uint32_t v_len16_3030_, uint32_t v_payload32_3031_){
_start:
{
uint32_t v___x_3032_; uint32_t v___x_3033_; uint32_t v___x_3034_; uint32_t v___x_3035_; uint32_t v___x_3036_; uint32_t v___x_3037_; uint32_t v___x_3038_; uint32_t v___x_3039_; uint32_t v___x_3040_; uint32_t v_lo32_3041_; uint64_t v___x_3042_; uint64_t v___x_3043_; uint64_t v___x_3044_; uint64_t v___x_3045_; uint64_t v___x_3046_;
v___x_3032_ = lean_uint8_to_uint32(v_tag_3028_);
v___x_3033_ = lean_uint8_to_uint32(v_flags_3029_);
v___x_3034_ = 8;
v___x_3035_ = lean_uint32_shift_left(v___x_3033_, v___x_3034_);
v___x_3036_ = lean_uint32_lor(v___x_3032_, v___x_3035_);
v___x_3037_ = 65535;
v___x_3038_ = lean_uint32_land(v_len16_3030_, v___x_3037_);
v___x_3039_ = 16;
v___x_3040_ = lean_uint32_shift_left(v___x_3038_, v___x_3039_);
v_lo32_3041_ = lean_uint32_lor(v___x_3036_, v___x_3040_);
v___x_3042_ = lean_uint32_to_uint64(v_lo32_3041_);
v___x_3043_ = lean_uint32_to_uint64(v_payload32_3031_);
v___x_3044_ = 32ULL;
v___x_3045_ = lean_uint64_shift_left(v___x_3043_, v___x_3044_);
v___x_3046_ = lean_uint64_lor(v___x_3042_, v___x_3045_);
return v___x_3046_;
}
}

LEAN_EXPORT uint8_t orb_wire_schema_migrate_step(uint32_t v_fromSchema_3093_, uint32_t v_toSchema_3094_, uint32_t v_currentSchema_3095_, uint64_t v_payloadBytes_3096_, uint64_t v_maxBytes_3097_){
_start:
{
uint8_t v___x_3098_;
v___x_3098_ = lean_uint32_dec_eq(v_fromSchema_3093_, v_currentSchema_3095_);
if (v___x_3098_ == 0)
{
uint8_t v___x_3099_;
v___x_3099_ = 0;
return v___x_3099_;
}
else
{
uint8_t v___x_3100_;
v___x_3100_ = lean_uint32_dec_lt(v_fromSchema_3093_, v_toSchema_3094_);
if (v___x_3100_ == 0)
{
uint8_t v___x_3101_;
v___x_3101_ = 0;
return v___x_3101_;
}
else
{
uint32_t v___x_3102_; uint32_t v___x_3103_; uint8_t v___x_3104_;
v___x_3102_ = lean_uint32_sub(v_toSchema_3094_, v_fromSchema_3093_);
v___x_3103_ = 1;
v___x_3104_ = lean_uint32_dec_eq(v___x_3102_, v___x_3103_);
if (v___x_3104_ == 0)
{
uint8_t v___x_3105_;
v___x_3105_ = 0;
return v___x_3105_;
}
else
{
uint64_t v___x_3106_; uint8_t v___x_3107_;
v___x_3106_ = 0ULL;
v___x_3107_ = lean_uint64_dec_lt(v___x_3106_, v_payloadBytes_3096_);
if (v___x_3107_ == 0)
{
uint8_t v___x_3108_;
v___x_3108_ = 0;
return v___x_3108_;
}
else
{
uint8_t v___x_3109_;
v___x_3109_ = lean_uint64_dec_le(v_payloadBytes_3096_, v_maxBytes_3097_);
if (v___x_3109_ == 0)
{
uint8_t v___x_3110_;
v___x_3110_ = 0;
return v___x_3110_;
}
else
{
uint8_t v___x_3111_;
v___x_3111_ = 1;
return v___x_3111_;
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_effect_admissible(uint8_t v_effectKind_3124_, uint8_t v_hasValidLease_3125_, uint8_t v_sessionCreated_3126_, uint8_t v_lineageVerified_3127_, uint8_t v_isArchived_3128_, uint8_t v_idempotencyFresh_3129_, uint8_t v_accountBound_3130_, uint8_t v_accountRejected_3131_, uint8_t v_firstByteLocked_3132_, uint8_t v_grammarAllowed_3133_, uint8_t v_envScrubbed_3134_, uint8_t v_budgetOk_3135_){
_start:
{
uint8_t v___x_3136_; uint8_t v___x_3137_;
v___x_3136_ = 1;
v___x_3137_ = lean_uint8_dec_eq(v_budgetOk_3135_, v___x_3136_);
if (v___x_3137_ == 0)
{
uint8_t v___x_3138_;
v___x_3138_ = 0;
return v___x_3138_;
}
else
{
uint8_t v___x_3139_; uint8_t v___x_3140_;
v___x_3139_ = 0;
v___x_3140_ = lean_uint8_dec_eq(v_effectKind_3124_, v___x_3139_);
if (v___x_3140_ == 0)
{
uint8_t v___x_3141_;
v___x_3141_ = lean_uint8_dec_eq(v_effectKind_3124_, v___x_3136_);
if (v___x_3141_ == 0)
{
uint8_t v___x_3142_; uint8_t v___x_3143_;
v___x_3142_ = 2;
v___x_3143_ = lean_uint8_dec_eq(v_effectKind_3124_, v___x_3142_);
if (v___x_3143_ == 0)
{
uint8_t v___x_3144_; uint8_t v___x_3145_;
v___x_3144_ = 3;
v___x_3145_ = lean_uint8_dec_eq(v_effectKind_3124_, v___x_3144_);
if (v___x_3145_ == 0)
{
uint8_t v___x_3146_; uint8_t v___x_3147_;
v___x_3146_ = 4;
v___x_3147_ = lean_uint8_dec_eq(v_effectKind_3124_, v___x_3146_);
if (v___x_3147_ == 0)
{
uint8_t v___x_3148_; uint8_t v___x_3149_;
v___x_3148_ = 5;
v___x_3149_ = lean_uint8_dec_eq(v_effectKind_3124_, v___x_3148_);
if (v___x_3149_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3150_;
v___x_3150_ = lean_uint8_dec_eq(v_hasValidLease_3125_, v___x_3136_);
if (v___x_3150_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3151_;
v___x_3151_ = lean_uint8_dec_eq(v_idempotencyFresh_3129_, v___x_3136_);
if (v___x_3151_ == 0)
{
return v___x_3139_;
}
else
{
return v___x_3136_;
}
}
}
}
else
{
uint8_t v___x_3152_;
v___x_3152_ = lean_uint8_dec_eq(v_grammarAllowed_3133_, v___x_3136_);
if (v___x_3152_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3153_;
v___x_3153_ = lean_uint8_dec_eq(v_envScrubbed_3134_, v___x_3136_);
if (v___x_3153_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3154_;
v___x_3154_ = lean_uint8_dec_eq(v_hasValidLease_3125_, v___x_3136_);
if (v___x_3154_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3155_;
v___x_3155_ = lean_uint8_dec_eq(v_isArchived_3128_, v___x_3139_);
if (v___x_3155_ == 0)
{
return v___x_3139_;
}
else
{
return v___x_3136_;
}
}
}
}
}
}
else
{
uint8_t v___x_3156_;
v___x_3156_ = lean_uint8_dec_eq(v_accountBound_3130_, v___x_3136_);
if (v___x_3156_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3157_;
v___x_3157_ = lean_uint8_dec_eq(v_accountRejected_3131_, v___x_3139_);
if (v___x_3157_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3158_;
v___x_3158_ = lean_uint8_dec_eq(v_firstByteLocked_3132_, v___x_3139_);
if (v___x_3158_ == 0)
{
return v___x_3139_;
}
else
{
return v___x_3136_;
}
}
}
}
}
else
{
uint8_t v___x_3159_;
v___x_3159_ = lean_uint8_dec_eq(v_hasValidLease_3125_, v___x_3136_);
if (v___x_3159_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3160_;
v___x_3160_ = lean_uint8_dec_eq(v_sessionCreated_3126_, v___x_3136_);
if (v___x_3160_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3161_;
v___x_3161_ = lean_uint8_dec_eq(v_lineageVerified_3127_, v___x_3136_);
if (v___x_3161_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3162_;
v___x_3162_ = lean_uint8_dec_eq(v_isArchived_3128_, v___x_3139_);
if (v___x_3162_ == 0)
{
return v___x_3139_;
}
else
{
return v___x_3136_;
}
}
}
}
}
}
else
{
uint8_t v___x_3163_;
v___x_3163_ = lean_uint8_dec_eq(v_hasValidLease_3125_, v___x_3136_);
if (v___x_3163_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3164_;
v___x_3164_ = lean_uint8_dec_eq(v_isArchived_3128_, v___x_3139_);
if (v___x_3164_ == 0)
{
return v___x_3139_;
}
else
{
uint8_t v___x_3165_;
v___x_3165_ = lean_uint8_dec_eq(v_idempotencyFresh_3129_, v___x_3136_);
if (v___x_3165_ == 0)
{
return v___x_3139_;
}
else
{
return v___x_3136_;
}
}
}
}
}
else
{
return v___x_3136_;
}
}
}
}

LEAN_EXPORT uint64_t orb_provider_pool_step(uint8_t v_hasBoundAccount_3192_, uint32_t v_boundAccountId_3193_, uint32_t v_candidateAccountId_3194_, uint8_t v_isRejected_3195_, uint8_t v_firstByteSent_3196_, uint8_t v_isFailoverAttempt_3197_, uint32_t v_attempts_3198_, uint32_t v_maxAttempts_3199_, uint64_t v_nowEpoch_3200_, uint64_t v_resetEpoch_3201_){
_start:
{
uint32_t v___y_3203_; uint32_t v___y_3204_; uint32_t v___y_3211_; uint32_t v___y_3214_; uint32_t v___y_3218_; uint32_t v___y_3221_; uint8_t v___x_3223_; uint32_t v___y_3225_; uint32_t v___y_3230_; uint8_t v___y_3231_; uint8_t v___y_3235_; uint32_t v___y_3236_; uint8_t v___y_3242_; uint32_t v___y_3243_; uint32_t v___y_3244_; uint8_t v___y_3249_; uint32_t v___y_3250_; uint8_t v___y_3251_; uint8_t v___y_3257_; uint32_t v___y_3258_; uint8_t v___y_3262_; uint32_t v___y_3263_; uint8_t v___y_3264_; uint8_t v___y_3268_; uint32_t v___y_3269_; uint8_t v___y_3270_; uint32_t v___y_3274_; uint8_t v___y_3275_; uint8_t v___x_3280_; uint32_t v___y_3282_;
v___x_3223_ = 1;
v___x_3280_ = lean_uint8_dec_eq(v_firstByteSent_3196_, v___x_3223_);
if (v___x_3280_ == 0)
{
uint32_t v___x_3286_;
v___x_3286_ = 0;
v___y_3282_ = v___x_3286_;
goto v___jp_3281_;
}
else
{
uint32_t v___x_3287_;
v___x_3287_ = 65536;
v___y_3282_ = v___x_3287_;
goto v___jp_3281_;
}
v___jp_3202_:
{
uint64_t v___x_3205_; uint64_t v___x_3206_; uint64_t v___x_3207_; uint64_t v___x_3208_; uint64_t v___x_3209_;
v___x_3205_ = lean_uint32_to_uint64(v___y_3203_);
v___x_3206_ = lean_uint32_to_uint64(v___y_3204_);
v___x_3207_ = 32ULL;
v___x_3208_ = lean_uint64_shift_left(v___x_3206_, v___x_3207_);
v___x_3209_ = lean_uint64_lor(v___x_3205_, v___x_3208_);
return v___x_3209_;
}
v___jp_3210_:
{
uint32_t v___x_3212_;
v___x_3212_ = 0;
v___y_3203_ = v___y_3211_;
v___y_3204_ = v___x_3212_;
goto v___jp_3202_;
}
v___jp_3213_:
{
uint32_t v___x_3215_; uint8_t v___x_3216_;
v___x_3215_ = 0;
v___x_3216_ = lean_uint32_dec_eq(v_candidateAccountId_3194_, v___x_3215_);
if (v___x_3216_ == 0)
{
v___y_3203_ = v___y_3214_;
v___y_3204_ = v_candidateAccountId_3194_;
goto v___jp_3202_;
}
else
{
v___y_3203_ = v___y_3214_;
v___y_3204_ = v___x_3215_;
goto v___jp_3202_;
}
}
v___jp_3217_:
{
uint32_t v___x_3219_;
v___x_3219_ = 0;
v___y_3203_ = v___y_3218_;
v___y_3204_ = v___x_3219_;
goto v___jp_3202_;
}
v___jp_3220_:
{
uint32_t v___x_3222_;
v___x_3222_ = 0;
v___y_3203_ = v___y_3221_;
v___y_3204_ = v___x_3222_;
goto v___jp_3202_;
}
v___jp_3224_:
{
uint8_t v___x_3226_;
v___x_3226_ = lean_uint8_dec_eq(v_isRejected_3195_, v___x_3223_);
if (v___x_3226_ == 0)
{
v___y_3214_ = v___y_3225_;
goto v___jp_3213_;
}
else
{
uint8_t v___x_3227_;
v___x_3227_ = lean_uint64_dec_lt(v_nowEpoch_3200_, v_resetEpoch_3201_);
if (v___x_3227_ == 0)
{
v___y_3214_ = v___y_3225_;
goto v___jp_3213_;
}
else
{
uint32_t v___x_3228_;
v___x_3228_ = 0;
v___y_3203_ = v___y_3225_;
v___y_3204_ = v___x_3228_;
goto v___jp_3202_;
}
}
}
v___jp_3229_:
{
uint8_t v___x_3232_;
v___x_3232_ = lean_uint8_dec_eq(v_hasBoundAccount_3192_, v___x_3223_);
if (v___x_3232_ == 0)
{
v___y_3225_ = v___y_3230_;
goto v___jp_3224_;
}
else
{
uint8_t v___x_3233_;
v___x_3233_ = lean_uint32_dec_eq(v_candidateAccountId_3194_, v_boundAccountId_3193_);
if (v___x_3233_ == 0)
{
v___y_3218_ = v___y_3230_;
goto v___jp_3217_;
}
else
{
if (v___y_3231_ == 0)
{
v___y_3225_ = v___y_3230_;
goto v___jp_3224_;
}
else
{
v___y_3218_ = v___y_3230_;
goto v___jp_3217_;
}
}
}
}
v___jp_3234_:
{
if (v___y_3235_ == 0)
{
uint8_t v___x_3237_;
v___x_3237_ = lean_uint8_dec_eq(v_isFailoverAttempt_3197_, v___x_3223_);
if (v___x_3237_ == 0)
{
v___y_3230_ = v___y_3236_;
v___y_3231_ = v___x_3237_;
goto v___jp_3229_;
}
else
{
uint32_t v___x_3238_; uint8_t v___x_3239_;
v___x_3238_ = 1;
v___x_3239_ = lean_uint32_dec_le(v___x_3238_, v_maxAttempts_3199_);
if (v___x_3239_ == 0)
{
v___y_3221_ = v___y_3236_;
goto v___jp_3220_;
}
else
{
uint8_t v___x_3240_;
v___x_3240_ = lean_uint32_dec_lt(v_attempts_3198_, v_maxAttempts_3199_);
if (v___x_3240_ == 0)
{
v___y_3221_ = v___y_3236_;
goto v___jp_3220_;
}
else
{
v___y_3230_ = v___y_3236_;
v___y_3231_ = v___y_3235_;
goto v___jp_3229_;
}
}
}
}
else
{
v___y_3211_ = v___y_3236_;
goto v___jp_3210_;
}
}
v___jp_3241_:
{
uint32_t v___x_3245_; uint32_t v___x_3246_; uint32_t v___x_3247_;
v___x_3245_ = 256;
v___x_3246_ = lean_uint32_add(v___y_3244_, v___x_3245_);
v___x_3247_ = lean_uint32_add(v___x_3246_, v___y_3243_);
v___y_3235_ = v___y_3242_;
v___y_3236_ = v___x_3247_;
goto v___jp_3234_;
}
v___jp_3248_:
{
uint32_t v___x_3252_; uint8_t v___x_3253_;
v___x_3252_ = 0;
v___x_3253_ = lean_uint32_dec_eq(v_candidateAccountId_3194_, v___x_3252_);
if (v___x_3253_ == 0)
{
if (v___y_3251_ == 0)
{
uint32_t v___x_3254_;
v___x_3254_ = 2;
v___y_3242_ = v___y_3249_;
v___y_3243_ = v___y_3250_;
v___y_3244_ = v___x_3254_;
goto v___jp_3241_;
}
else
{
uint32_t v___x_3255_;
v___x_3255_ = 1;
v___y_3242_ = v___y_3249_;
v___y_3243_ = v___y_3250_;
v___y_3244_ = v___x_3255_;
goto v___jp_3241_;
}
}
else
{
v___y_3235_ = v___y_3249_;
v___y_3236_ = v___y_3250_;
goto v___jp_3234_;
}
}
v___jp_3256_:
{
uint32_t v___x_3259_; uint32_t v___x_3260_;
v___x_3259_ = 4;
v___x_3260_ = lean_uint32_add(v___x_3259_, v___y_3258_);
v___y_3235_ = v___y_3257_;
v___y_3236_ = v___x_3260_;
goto v___jp_3234_;
}
v___jp_3261_:
{
uint8_t v___x_3265_;
v___x_3265_ = lean_uint8_dec_eq(v_isRejected_3195_, v___x_3223_);
if (v___x_3265_ == 0)
{
v___y_3249_ = v___y_3262_;
v___y_3250_ = v___y_3263_;
v___y_3251_ = v___y_3264_;
goto v___jp_3248_;
}
else
{
uint8_t v___x_3266_;
v___x_3266_ = lean_uint64_dec_lt(v_nowEpoch_3200_, v_resetEpoch_3201_);
if (v___x_3266_ == 0)
{
v___y_3249_ = v___y_3262_;
v___y_3250_ = v___y_3263_;
v___y_3251_ = v___y_3264_;
goto v___jp_3248_;
}
else
{
v___y_3235_ = v___y_3262_;
v___y_3236_ = v___y_3263_;
goto v___jp_3234_;
}
}
}
v___jp_3267_:
{
uint8_t v___x_3271_;
v___x_3271_ = lean_uint8_dec_eq(v_hasBoundAccount_3192_, v___x_3223_);
if (v___x_3271_ == 0)
{
v___y_3262_ = v___y_3268_;
v___y_3263_ = v___y_3269_;
v___y_3264_ = v___x_3271_;
goto v___jp_3261_;
}
else
{
uint8_t v___x_3272_;
v___x_3272_ = lean_uint32_dec_eq(v_candidateAccountId_3194_, v_boundAccountId_3193_);
if (v___x_3272_ == 0)
{
v___y_3235_ = v___y_3268_;
v___y_3236_ = v___y_3269_;
goto v___jp_3234_;
}
else
{
if (v___y_3270_ == 0)
{
v___y_3262_ = v___y_3268_;
v___y_3263_ = v___y_3269_;
v___y_3264_ = v___x_3271_;
goto v___jp_3261_;
}
else
{
v___y_3235_ = v___y_3268_;
v___y_3236_ = v___y_3269_;
goto v___jp_3234_;
}
}
}
}
v___jp_3273_:
{
uint8_t v___x_3276_;
v___x_3276_ = lean_uint8_dec_eq(v_isFailoverAttempt_3197_, v___x_3223_);
if (v___x_3276_ == 0)
{
v___y_3268_ = v___y_3275_;
v___y_3269_ = v___y_3274_;
v___y_3270_ = v___x_3276_;
goto v___jp_3267_;
}
else
{
uint32_t v___x_3277_; uint8_t v___x_3278_;
v___x_3277_ = 1;
v___x_3278_ = lean_uint32_dec_le(v___x_3277_, v_maxAttempts_3199_);
if (v___x_3278_ == 0)
{
v___y_3257_ = v___y_3275_;
v___y_3258_ = v___y_3274_;
goto v___jp_3256_;
}
else
{
uint8_t v___x_3279_;
v___x_3279_ = lean_uint32_dec_lt(v_attempts_3198_, v_maxAttempts_3199_);
if (v___x_3279_ == 0)
{
v___y_3257_ = v___y_3275_;
v___y_3258_ = v___y_3274_;
goto v___jp_3256_;
}
else
{
v___y_3268_ = v___y_3275_;
v___y_3269_ = v___y_3274_;
v___y_3270_ = v___y_3275_;
goto v___jp_3267_;
}
}
}
}
v___jp_3281_:
{
if (v___x_3280_ == 0)
{
v___y_3274_ = v___y_3282_;
v___y_3275_ = v___x_3280_;
goto v___jp_3273_;
}
else
{
uint8_t v___x_3283_;
v___x_3283_ = lean_uint8_dec_eq(v_isFailoverAttempt_3197_, v___x_3223_);
if (v___x_3283_ == 0)
{
v___y_3274_ = v___y_3282_;
v___y_3275_ = v___x_3283_;
goto v___jp_3273_;
}
else
{
uint32_t v___x_3284_; uint32_t v___x_3285_;
v___x_3284_ = 3;
v___x_3285_ = lean_uint32_add(v___x_3284_, v___y_3282_);
v___y_3211_ = v___x_3285_;
goto v___jp_3210_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_route_argmin_step(uint8_t v_hasBest_3310_, uint32_t v_bestId_3311_, uint64_t v_bestScore_3312_, uint32_t v_candId_3313_, uint64_t v_candScore_3314_, uint8_t v_candAdmissible_3315_){
_start:
{
uint32_t v___y_3317_; uint32_t v___y_3318_; uint8_t v___x_3326_; uint32_t v___y_3328_; uint8_t v___x_3335_;
v___x_3326_ = 1;
v___x_3335_ = lean_uint8_dec_eq(v_candAdmissible_3315_, v___x_3326_);
if (v___x_3335_ == 0)
{
goto v___jp_3331_;
}
else
{
uint8_t v___x_3336_; uint8_t v___x_3337_;
v___x_3336_ = 0;
v___x_3337_ = lean_uint8_dec_eq(v_hasBest_3310_, v___x_3336_);
if (v___x_3337_ == 0)
{
uint8_t v___x_3338_;
v___x_3338_ = lean_uint64_dec_lt(v_candScore_3314_, v_bestScore_3312_);
if (v___x_3338_ == 0)
{
goto v___jp_3331_;
}
else
{
goto v___jp_3324_;
}
}
else
{
goto v___jp_3324_;
}
}
v___jp_3316_:
{
uint64_t v___x_3319_; uint64_t v___x_3320_; uint64_t v___x_3321_; uint64_t v___x_3322_; uint64_t v___x_3323_;
v___x_3319_ = lean_uint32_to_uint64(v___y_3317_);
v___x_3320_ = lean_uint32_to_uint64(v___y_3318_);
v___x_3321_ = 32ULL;
v___x_3322_ = lean_uint64_shift_left(v___x_3320_, v___x_3321_);
v___x_3323_ = lean_uint64_lor(v___x_3319_, v___x_3322_);
return v___x_3323_;
}
v___jp_3324_:
{
uint32_t v___x_3325_;
v___x_3325_ = 257;
v___y_3317_ = v___x_3325_;
v___y_3318_ = v_candId_3313_;
goto v___jp_3316_;
}
v___jp_3327_:
{
uint8_t v___x_3329_;
v___x_3329_ = lean_uint8_dec_eq(v_hasBest_3310_, v___x_3326_);
if (v___x_3329_ == 0)
{
uint32_t v___x_3330_;
v___x_3330_ = 0;
v___y_3317_ = v___y_3328_;
v___y_3318_ = v___x_3330_;
goto v___jp_3316_;
}
else
{
v___y_3317_ = v___y_3328_;
v___y_3318_ = v_bestId_3311_;
goto v___jp_3316_;
}
}
v___jp_3331_:
{
uint8_t v___x_3332_;
v___x_3332_ = lean_uint8_dec_eq(v_hasBest_3310_, v___x_3326_);
if (v___x_3332_ == 0)
{
uint32_t v___x_3333_;
v___x_3333_ = 0;
v___y_3328_ = v___x_3333_;
goto v___jp_3327_;
}
else
{
uint32_t v___x_3334_;
v___x_3334_ = 1;
v___y_3328_ = v___x_3334_;
goto v___jp_3327_;
}
}
}
}

LEAN_EXPORT uint64_t orb_mission_control_step(uint8_t v_isArchived_3353_, uint32_t v_activeTrackWriters_3354_, uint8_t v_hasLease_3355_, uint8_t v_msgAlreadyDelivered_3356_, uint8_t v_isResume_3357_, uint8_t v_sessionCreated_3358_, uint8_t v_lineageVerified_3359_, uint8_t v_rolloutExists_3360_, uint8_t v_hasFallbackPrompt_3361_){
_start:
{
uint32_t v___y_3363_; uint32_t v___y_3364_; uint32_t v___y_3371_; uint8_t v___x_3373_; uint32_t v___y_3375_; uint8_t v___x_3379_; uint32_t v___y_3381_;
v___x_3373_ = 1;
v___x_3379_ = lean_uint8_dec_eq(v_isArchived_3353_, v___x_3373_);
if (v___x_3379_ == 0)
{
uint8_t v___x_3400_;
v___x_3400_ = lean_uint8_dec_eq(v_msgAlreadyDelivered_3356_, v___x_3373_);
if (v___x_3400_ == 0)
{
uint8_t v___x_3401_;
v___x_3401_ = lean_uint8_dec_eq(v_hasLease_3355_, v___x_3373_);
if (v___x_3401_ == 0)
{
goto v___jp_3394_;
}
else
{
uint32_t v___x_3402_; uint8_t v___x_3403_;
v___x_3402_ = 0;
v___x_3403_ = lean_uint32_dec_eq(v_activeTrackWriters_3354_, v___x_3402_);
if (v___x_3403_ == 0)
{
goto v___jp_3394_;
}
else
{
uint8_t v___x_3404_;
v___x_3404_ = lean_uint8_dec_eq(v_isResume_3357_, v___x_3373_);
if (v___x_3404_ == 0)
{
uint32_t v___x_3405_;
v___x_3405_ = 257;
v___y_3381_ = v___x_3405_;
goto v___jp_3380_;
}
else
{
uint8_t v___x_3406_;
v___x_3406_ = lean_uint8_dec_eq(v_sessionCreated_3358_, v___x_3373_);
if (v___x_3406_ == 0)
{
goto v___jp_3396_;
}
else
{
uint8_t v___x_3407_;
v___x_3407_ = lean_uint8_dec_eq(v_lineageVerified_3359_, v___x_3373_);
if (v___x_3407_ == 0)
{
goto v___jp_3396_;
}
else
{
uint8_t v___x_3408_;
v___x_3408_ = lean_uint8_dec_eq(v_rolloutExists_3360_, v___x_3373_);
if (v___x_3408_ == 0)
{
goto v___jp_3396_;
}
else
{
uint32_t v___x_3409_;
v___x_3409_ = 258;
v___y_3381_ = v___x_3409_;
goto v___jp_3380_;
}
}
}
}
}
}
}
else
{
uint32_t v___x_3410_;
v___x_3410_ = 4;
v___y_3381_ = v___x_3410_;
goto v___jp_3380_;
}
}
else
{
uint32_t v___x_3411_;
v___x_3411_ = 65536;
v___y_3381_ = v___x_3411_;
goto v___jp_3380_;
}
v___jp_3362_:
{
uint64_t v___x_3365_; uint64_t v___x_3366_; uint64_t v___x_3367_; uint64_t v___x_3368_; uint64_t v___x_3369_;
v___x_3365_ = lean_uint32_to_uint64(v___y_3363_);
v___x_3366_ = lean_uint32_to_uint64(v___y_3364_);
v___x_3367_ = 32ULL;
v___x_3368_ = lean_uint64_shift_left(v___x_3366_, v___x_3367_);
v___x_3369_ = lean_uint64_lor(v___x_3365_, v___x_3368_);
return v___x_3369_;
}
v___jp_3370_:
{
uint32_t v___x_3372_;
v___x_3372_ = 0;
v___y_3363_ = v___y_3371_;
v___y_3364_ = v___x_3372_;
goto v___jp_3362_;
}
v___jp_3374_:
{
uint8_t v___x_3376_;
v___x_3376_ = lean_uint8_dec_eq(v_hasFallbackPrompt_3361_, v___x_3373_);
if (v___x_3376_ == 0)
{
uint32_t v___x_3377_;
v___x_3377_ = 0;
v___y_3363_ = v___y_3375_;
v___y_3364_ = v___x_3377_;
goto v___jp_3362_;
}
else
{
uint32_t v___x_3378_;
v___x_3378_ = 1;
v___y_3363_ = v___y_3375_;
v___y_3364_ = v___x_3378_;
goto v___jp_3362_;
}
}
v___jp_3380_:
{
if (v___x_3379_ == 0)
{
uint8_t v___x_3382_;
v___x_3382_ = lean_uint8_dec_eq(v_msgAlreadyDelivered_3356_, v___x_3373_);
if (v___x_3382_ == 0)
{
uint8_t v___x_3383_;
v___x_3383_ = lean_uint8_dec_eq(v_hasLease_3355_, v___x_3373_);
if (v___x_3383_ == 0)
{
v___y_3371_ = v___y_3381_;
goto v___jp_3370_;
}
else
{
uint32_t v___x_3384_; uint8_t v___x_3385_;
v___x_3384_ = 0;
v___x_3385_ = lean_uint32_dec_eq(v_activeTrackWriters_3354_, v___x_3384_);
if (v___x_3385_ == 0)
{
v___y_3371_ = v___y_3381_;
goto v___jp_3370_;
}
else
{
uint8_t v___x_3386_;
v___x_3386_ = lean_uint8_dec_eq(v_isResume_3357_, v___x_3373_);
if (v___x_3386_ == 0)
{
uint32_t v___x_3387_;
v___x_3387_ = 1;
v___y_3363_ = v___y_3381_;
v___y_3364_ = v___x_3387_;
goto v___jp_3362_;
}
else
{
uint8_t v___x_3388_;
v___x_3388_ = lean_uint8_dec_eq(v_sessionCreated_3358_, v___x_3373_);
if (v___x_3388_ == 0)
{
v___y_3375_ = v___y_3381_;
goto v___jp_3374_;
}
else
{
uint8_t v___x_3389_;
v___x_3389_ = lean_uint8_dec_eq(v_lineageVerified_3359_, v___x_3373_);
if (v___x_3389_ == 0)
{
v___y_3375_ = v___y_3381_;
goto v___jp_3374_;
}
else
{
uint8_t v___x_3390_;
v___x_3390_ = lean_uint8_dec_eq(v_rolloutExists_3360_, v___x_3373_);
if (v___x_3390_ == 0)
{
v___y_3375_ = v___y_3381_;
goto v___jp_3374_;
}
else
{
uint32_t v___x_3391_;
v___x_3391_ = 1;
v___y_3363_ = v___y_3381_;
v___y_3364_ = v___x_3391_;
goto v___jp_3362_;
}
}
}
}
}
}
}
else
{
uint32_t v___x_3392_;
v___x_3392_ = 0;
v___y_3363_ = v___y_3381_;
v___y_3364_ = v___x_3392_;
goto v___jp_3362_;
}
}
else
{
uint32_t v___x_3393_;
v___x_3393_ = 0;
v___y_3363_ = v___y_3381_;
v___y_3364_ = v___x_3393_;
goto v___jp_3362_;
}
}
v___jp_3394_:
{
uint32_t v___x_3395_;
v___x_3395_ = 5;
v___y_3381_ = v___x_3395_;
goto v___jp_3380_;
}
v___jp_3396_:
{
uint8_t v___x_3397_;
v___x_3397_ = lean_uint8_dec_eq(v_hasFallbackPrompt_3361_, v___x_3373_);
if (v___x_3397_ == 0)
{
uint32_t v___x_3398_;
v___x_3398_ = 6;
v___y_3381_ = v___x_3398_;
goto v___jp_3380_;
}
else
{
uint32_t v___x_3399_;
v___x_3399_ = 771;
v___y_3381_ = v___x_3399_;
goto v___jp_3380_;
}
}
}
}

LEAN_EXPORT uint64_t orb_fork_home_step(uint8_t v_isForkOrSide_3480_, uint8_t v_sourceExists_3481_, uint8_t v_sourceIsSymlink_3482_, uint8_t v_sameWorkspace_3483_, uint8_t v_sameNode_3484_, uint8_t v_hasCommittedTransfer_3485_, uint8_t v_requestedOverrideHome_3486_){
_start:
{
uint32_t v___y_3488_; uint32_t v___y_3489_; uint32_t v___y_3496_; uint8_t v___x_3498_; uint8_t v___y_3500_; uint8_t v___x_3510_;
v___x_3498_ = 1;
v___x_3510_ = lean_uint8_dec_eq(v_sourceExists_3481_, v___x_3498_);
if (v___x_3510_ == 0)
{
v___y_3500_ = v___x_3510_;
goto v___jp_3499_;
}
else
{
uint8_t v___x_3511_; uint8_t v___x_3512_;
v___x_3511_ = 0;
v___x_3512_ = lean_uint8_dec_eq(v_sourceIsSymlink_3482_, v___x_3511_);
if (v___x_3512_ == 0)
{
v___y_3500_ = v___x_3512_;
goto v___jp_3499_;
}
else
{
uint8_t v___x_3513_;
v___x_3513_ = lean_uint8_dec_eq(v_sameWorkspace_3483_, v___x_3498_);
if (v___x_3513_ == 0)
{
v___y_3500_ = v___x_3513_;
goto v___jp_3499_;
}
else
{
uint8_t v___x_3514_;
v___x_3514_ = lean_uint8_dec_eq(v_sameNode_3484_, v___x_3498_);
v___y_3500_ = v___x_3514_;
goto v___jp_3499_;
}
}
}
v___jp_3487_:
{
uint64_t v___x_3490_; uint64_t v___x_3491_; uint64_t v___x_3492_; uint64_t v___x_3493_; uint64_t v___x_3494_;
v___x_3490_ = lean_uint32_to_uint64(v___y_3488_);
v___x_3491_ = lean_uint32_to_uint64(v___y_3489_);
v___x_3492_ = 32ULL;
v___x_3493_ = lean_uint64_shift_left(v___x_3491_, v___x_3492_);
v___x_3494_ = lean_uint64_lor(v___x_3490_, v___x_3493_);
return v___x_3494_;
}
v___jp_3495_:
{
uint32_t v___x_3497_;
v___x_3497_ = 0;
v___y_3488_ = v___y_3496_;
v___y_3489_ = v___x_3497_;
goto v___jp_3487_;
}
v___jp_3499_:
{
uint8_t v___x_3501_; uint8_t v___x_3502_;
v___x_3501_ = 0;
v___x_3502_ = lean_uint8_dec_eq(v_isForkOrSide_3480_, v___x_3501_);
if (v___x_3502_ == 0)
{
if (v___y_3500_ == 0)
{
uint32_t v___x_3503_; uint32_t v___x_3504_;
v___x_3503_ = 131072;
v___x_3504_ = 78;
v___y_3488_ = v___x_3503_;
v___y_3489_ = v___x_3504_;
goto v___jp_3487_;
}
else
{
uint8_t v___x_3505_;
v___x_3505_ = lean_uint8_dec_eq(v_hasCommittedTransfer_3485_, v___x_3498_);
if (v___x_3505_ == 0)
{
uint32_t v___x_3506_;
v___x_3506_ = 131842;
v___y_3496_ = v___x_3506_;
goto v___jp_3495_;
}
else
{
uint32_t v___x_3507_;
v___x_3507_ = 131843;
v___y_3496_ = v___x_3507_;
goto v___jp_3495_;
}
}
}
else
{
uint32_t v___x_3508_; uint32_t v___x_3509_;
v___x_3508_ = 131329;
v___x_3509_ = 0;
v___y_3488_ = v___x_3508_;
v___y_3489_ = v___x_3509_;
goto v___jp_3487_;
}
}
}
}

LEAN_EXPORT uint64_t orb_privd_command_step(uint8_t v_leaseValid_3531_, uint8_t v_grantScope_3532_, uint8_t v_commandClass_3533_, uint8_t v_unitMatchesAllowed_3534_, uint8_t v_hasShellMetacharOrFlagBypass_3535_, uint8_t v_hasPathTraversalOrSymlink_3536_, uint8_t v_hasUnsafeEnvVar_3537_, uint8_t v_requireForceCmd_3538_){
_start:
{
uint32_t v___y_3540_; uint32_t v___y_3541_; uint32_t v___y_3548_; uint8_t v___x_3557_; uint8_t v___x_3558_;
v___x_3557_ = 1;
v___x_3558_ = lean_uint8_dec_eq(v_leaseValid_3531_, v___x_3557_);
if (v___x_3558_ == 0)
{
goto v___jp_3553_;
}
else
{
uint8_t v___x_3559_; uint8_t v___x_3560_;
v___x_3559_ = 0;
v___x_3560_ = lean_uint8_dec_eq(v_hasShellMetacharOrFlagBypass_3535_, v___x_3559_);
if (v___x_3560_ == 0)
{
goto v___jp_3553_;
}
else
{
uint8_t v___x_3561_;
v___x_3561_ = lean_uint8_dec_eq(v_hasPathTraversalOrSymlink_3536_, v___x_3559_);
if (v___x_3561_ == 0)
{
goto v___jp_3553_;
}
else
{
uint8_t v___x_3562_;
v___x_3562_ = lean_uint8_dec_eq(v_hasUnsafeEnvVar_3537_, v___x_3559_);
if (v___x_3562_ == 0)
{
goto v___jp_3553_;
}
else
{
uint8_t v___x_3563_; uint8_t v___x_3575_;
v___x_3563_ = 2;
v___x_3575_ = lean_uint8_dec_le(v_grantScope_3532_, v___x_3563_);
if (v___x_3575_ == 0)
{
uint32_t v___x_3576_;
v___x_3576_ = 1536;
v___y_3548_ = v___x_3576_;
goto v___jp_3547_;
}
else
{
uint8_t v___x_3577_;
v___x_3577_ = lean_uint8_dec_eq(v_commandClass_3533_, v___x_3557_);
if (v___x_3577_ == 0)
{
uint8_t v___x_3578_;
v___x_3578_ = lean_uint8_dec_eq(v_commandClass_3533_, v___x_3563_);
if (v___x_3578_ == 0)
{
goto v___jp_3570_;
}
else
{
uint8_t v___x_3579_;
v___x_3579_ = lean_uint8_dec_le(v___x_3557_, v_grantScope_3532_);
if (v___x_3579_ == 0)
{
goto v___jp_3570_;
}
else
{
uint8_t v___x_3580_;
v___x_3580_ = lean_uint8_dec_eq(v_unitMatchesAllowed_3534_, v___x_3557_);
if (v___x_3580_ == 0)
{
goto v___jp_3570_;
}
else
{
uint32_t v___x_3581_;
v___x_3581_ = 1794;
v___y_3548_ = v___x_3581_;
goto v___jp_3547_;
}
}
}
}
else
{
uint32_t v___x_3582_;
v___x_3582_ = 1793;
v___y_3548_ = v___x_3582_;
goto v___jp_3547_;
}
}
v___jp_3564_:
{
uint8_t v___x_3565_; uint8_t v___x_3566_;
v___x_3565_ = 4;
v___x_3566_ = lean_uint8_dec_eq(v_commandClass_3533_, v___x_3565_);
if (v___x_3566_ == 0)
{
goto v___jp_3555_;
}
else
{
uint8_t v___x_3567_;
v___x_3567_ = lean_uint8_dec_eq(v_grantScope_3532_, v___x_3563_);
if (v___x_3567_ == 0)
{
goto v___jp_3555_;
}
else
{
uint8_t v___x_3568_;
v___x_3568_ = lean_uint8_dec_eq(v_requireForceCmd_3538_, v___x_3559_);
if (v___x_3568_ == 0)
{
goto v___jp_3555_;
}
else
{
uint32_t v___x_3569_;
v___x_3569_ = 1795;
v___y_3548_ = v___x_3569_;
goto v___jp_3547_;
}
}
}
}
v___jp_3570_:
{
uint8_t v___x_3571_; uint8_t v___x_3572_;
v___x_3571_ = 3;
v___x_3572_ = lean_uint8_dec_eq(v_commandClass_3533_, v___x_3571_);
if (v___x_3572_ == 0)
{
goto v___jp_3564_;
}
else
{
uint8_t v___x_3573_;
v___x_3573_ = lean_uint8_dec_le(v___x_3557_, v_grantScope_3532_);
if (v___x_3573_ == 0)
{
goto v___jp_3564_;
}
else
{
uint32_t v___x_3574_;
v___x_3574_ = 1794;
v___y_3548_ = v___x_3574_;
goto v___jp_3547_;
}
}
}
}
}
}
}
v___jp_3539_:
{
uint64_t v___x_3542_; uint64_t v___x_3543_; uint64_t v___x_3544_; uint64_t v___x_3545_; uint64_t v___x_3546_;
v___x_3542_ = lean_uint32_to_uint64(v___y_3540_);
v___x_3543_ = lean_uint32_to_uint64(v___y_3541_);
v___x_3544_ = 32ULL;
v___x_3545_ = lean_uint64_shift_left(v___x_3543_, v___x_3544_);
v___x_3546_ = lean_uint64_lor(v___x_3542_, v___x_3545_);
return v___x_3546_;
}
v___jp_3547_:
{
uint32_t v___x_3549_; uint8_t v___x_3550_;
v___x_3549_ = 1536;
v___x_3550_ = lean_uint32_dec_eq(v___y_3548_, v___x_3549_);
if (v___x_3550_ == 0)
{
uint32_t v___x_3551_;
v___x_3551_ = 0;
v___y_3540_ = v___y_3548_;
v___y_3541_ = v___x_3551_;
goto v___jp_3539_;
}
else
{
uint32_t v___x_3552_;
v___x_3552_ = 126;
v___y_3540_ = v___y_3548_;
v___y_3541_ = v___x_3552_;
goto v___jp_3539_;
}
}
v___jp_3553_:
{
uint32_t v___x_3554_;
v___x_3554_ = 1536;
v___y_3548_ = v___x_3554_;
goto v___jp_3547_;
}
v___jp_3555_:
{
uint32_t v___x_3556_;
v___x_3556_ = 1536;
v___y_3548_ = v___x_3556_;
goto v___jp_3547_;
}
}
}

LEAN_EXPORT uint64_t orb_ssh_identity_step(uint8_t v_isWorkerOrContainerTarget_3601_, uint8_t v_bundleHasControlPlaneKey_3602_, uint8_t v_parentDirIsSymlink_3603_, uint8_t v_pubKeyIsEd25519WithoutPrivate_3604_, uint8_t v_proxyJumpValid_3605_, uint8_t v_codexCyberProgramValid_3606_, uint8_t v_codexGoalBudgetExhausted_3607_){
_start:
{
uint32_t v___y_3609_; uint32_t v___y_3610_; uint32_t v___y_3617_; uint32_t v___y_3625_; uint8_t v___x_3632_; uint8_t v___x_3633_;
v___x_3632_ = 0;
v___x_3633_ = lean_uint8_dec_eq(v_parentDirIsSymlink_3603_, v___x_3632_);
if (v___x_3633_ == 0)
{
goto v___jp_3619_;
}
else
{
uint8_t v___x_3634_; uint8_t v___x_3635_;
v___x_3634_ = 1;
v___x_3635_ = lean_uint8_dec_eq(v_pubKeyIsEd25519WithoutPrivate_3604_, v___x_3634_);
if (v___x_3635_ == 0)
{
goto v___jp_3619_;
}
else
{
uint8_t v___x_3636_;
v___x_3636_ = lean_uint8_dec_eq(v_proxyJumpValid_3605_, v___x_3634_);
if (v___x_3636_ == 0)
{
goto v___jp_3619_;
}
else
{
uint8_t v___x_3637_;
v___x_3637_ = lean_uint8_dec_eq(v_codexCyberProgramValid_3606_, v___x_3634_);
if (v___x_3637_ == 0)
{
goto v___jp_3619_;
}
else
{
uint8_t v___x_3638_;
v___x_3638_ = lean_uint8_dec_eq(v_codexGoalBudgetExhausted_3607_, v___x_3632_);
if (v___x_3638_ == 0)
{
goto v___jp_3619_;
}
else
{
uint8_t v___x_3639_;
v___x_3639_ = lean_uint8_dec_eq(v_isWorkerOrContainerTarget_3601_, v___x_3634_);
if (v___x_3639_ == 0)
{
goto v___jp_3627_;
}
else
{
uint8_t v___x_3640_;
v___x_3640_ = lean_uint8_dec_eq(v_bundleHasControlPlaneKey_3602_, v___x_3634_);
if (v___x_3640_ == 0)
{
goto v___jp_3627_;
}
else
{
goto v___jp_3619_;
}
}
}
}
}
}
}
v___jp_3608_:
{
uint64_t v___x_3611_; uint64_t v___x_3612_; uint64_t v___x_3613_; uint64_t v___x_3614_; uint64_t v___x_3615_;
v___x_3611_ = lean_uint32_to_uint64(v___y_3609_);
v___x_3612_ = lean_uint32_to_uint64(v___y_3610_);
v___x_3613_ = 32ULL;
v___x_3614_ = lean_uint64_shift_left(v___x_3612_, v___x_3613_);
v___x_3615_ = lean_uint64_lor(v___x_3611_, v___x_3614_);
return v___x_3615_;
}
v___jp_3616_:
{
uint32_t v___x_3618_;
v___x_3618_ = 78;
v___y_3609_ = v___y_3617_;
v___y_3610_ = v___x_3618_;
goto v___jp_3608_;
}
v___jp_3619_:
{
uint8_t v___x_3620_; uint8_t v___x_3621_;
v___x_3620_ = 1;
v___x_3621_ = lean_uint8_dec_eq(v_isWorkerOrContainerTarget_3601_, v___x_3620_);
if (v___x_3621_ == 0)
{
uint32_t v___x_3622_;
v___x_3622_ = 1024;
v___y_3617_ = v___x_3622_;
goto v___jp_3616_;
}
else
{
uint32_t v___x_3623_;
v___x_3623_ = 1536;
v___y_3617_ = v___x_3623_;
goto v___jp_3616_;
}
}
v___jp_3624_:
{
uint32_t v___x_3626_;
v___x_3626_ = 0;
v___y_3609_ = v___y_3625_;
v___y_3610_ = v___x_3626_;
goto v___jp_3608_;
}
v___jp_3627_:
{
uint8_t v___x_3628_; uint8_t v___x_3629_;
v___x_3628_ = 1;
v___x_3629_ = lean_uint8_dec_eq(v_isWorkerOrContainerTarget_3601_, v___x_3628_);
if (v___x_3629_ == 0)
{
uint32_t v___x_3630_;
v___x_3630_ = 1282;
v___y_3625_ = v___x_3630_;
goto v___jp_3624_;
}
else
{
uint32_t v___x_3631_;
v___x_3631_ = 1793;
v___y_3625_ = v___x_3631_;
goto v___jp_3624_;
}
}
}
}

LEAN_EXPORT uint64_t orb_agent_event_normalize_step(uint8_t v_harnessKind_3657_, uint8_t v_rawEventKind_3658_, uint8_t v_isCompleted_3659_, uint8_t v_hasNonEmptyText_3660_, uint32_t v_sessionMatchesExpected_3661_, uint32_t v_isDuplicateTurnOrTool_3662_, uint32_t v_payloadBytes_3663_, uint32_t v_maxPayloadBytes_3664_){
_start:
{
uint32_t v___y_3666_; uint32_t v___y_3667_; uint8_t v_bounded_3673_; uint32_t v___y_3675_; uint8_t v___x_3678_; uint8_t v_harnessValid_3679_; uint8_t v___y_3681_; uint32_t v___x_3715_; uint8_t v___x_3716_;
v_bounded_3673_ = lean_uint32_dec_le(v_payloadBytes_3663_, v_maxPayloadBytes_3664_);
v___x_3678_ = 5;
v_harnessValid_3679_ = lean_uint8_dec_le(v_harnessKind_3657_, v___x_3678_);
v___x_3715_ = 1;
v___x_3716_ = lean_uint32_dec_eq(v_sessionMatchesExpected_3661_, v___x_3715_);
if (v___x_3716_ == 0)
{
uint8_t v___x_3717_; uint8_t v___x_3718_;
v___x_3717_ = 0;
v___x_3718_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3717_);
if (v___x_3718_ == 0)
{
uint8_t v___x_3719_; uint8_t v___x_3720_;
v___x_3719_ = 1;
v___x_3720_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3719_);
if (v___x_3720_ == 0)
{
uint8_t v___x_3721_; uint8_t v___x_3722_;
v___x_3721_ = 7;
v___x_3722_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3721_);
v___y_3681_ = v___x_3722_;
goto v___jp_3680_;
}
else
{
v___y_3681_ = v___x_3720_;
goto v___jp_3680_;
}
}
else
{
v___y_3681_ = v___x_3718_;
goto v___jp_3680_;
}
}
else
{
v___y_3681_ = v___x_3716_;
goto v___jp_3680_;
}
v___jp_3665_:
{
uint64_t v___x_3668_; uint64_t v___x_3669_; uint64_t v___x_3670_; uint64_t v___x_3671_; uint64_t v___x_3672_;
v___x_3668_ = lean_uint32_to_uint64(v___y_3666_);
v___x_3669_ = lean_uint32_to_uint64(v___y_3667_);
v___x_3670_ = 32ULL;
v___x_3671_ = lean_uint64_shift_left(v___x_3669_, v___x_3670_);
v___x_3672_ = lean_uint64_lor(v___x_3668_, v___x_3671_);
return v___x_3672_;
}
v___jp_3674_:
{
if (v_bounded_3673_ == 0)
{
v___y_3666_ = v___y_3675_;
v___y_3667_ = v_maxPayloadBytes_3664_;
goto v___jp_3665_;
}
else
{
v___y_3666_ = v___y_3675_;
v___y_3667_ = v_payloadBytes_3663_;
goto v___jp_3665_;
}
}
v___jp_3676_:
{
uint32_t v___x_3677_;
v___x_3677_ = 2049;
v___y_3675_ = v___x_3677_;
goto v___jp_3674_;
}
v___jp_3680_:
{
if (v_bounded_3673_ == 0)
{
uint32_t v___x_3682_;
v___x_3682_ = 2048;
v___y_3675_ = v___x_3682_;
goto v___jp_3674_;
}
else
{
if (v_harnessValid_3679_ == 0)
{
goto v___jp_3676_;
}
else
{
if (v___y_3681_ == 0)
{
goto v___jp_3676_;
}
else
{
uint32_t v___x_3683_; uint8_t v_notDup_3684_;
v___x_3683_ = 0;
v_notDup_3684_ = lean_uint32_dec_eq(v_isDuplicateTurnOrTool_3662_, v___x_3683_);
if (v_notDup_3684_ == 0)
{
goto v___jp_3676_;
}
else
{
uint8_t v___x_3685_; uint8_t v___x_3686_;
v___x_3685_ = 0;
v___x_3686_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3685_);
if (v___x_3686_ == 0)
{
uint8_t v___x_3687_; uint8_t v___x_3688_;
v___x_3687_ = 1;
v___x_3688_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3687_);
if (v___x_3688_ == 0)
{
uint8_t v___x_3689_; uint8_t v___x_3690_;
v___x_3689_ = 2;
v___x_3690_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3689_);
if (v___x_3690_ == 0)
{
uint8_t v___x_3691_; uint8_t v___x_3692_;
v___x_3691_ = 3;
v___x_3692_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3691_);
if (v___x_3692_ == 0)
{
uint8_t v___x_3693_; uint8_t v___x_3694_;
v___x_3693_ = 4;
v___x_3694_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3693_);
if (v___x_3694_ == 0)
{
uint8_t v___x_3695_;
v___x_3695_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3678_);
if (v___x_3695_ == 0)
{
uint8_t v___x_3696_; uint8_t v___x_3697_;
v___x_3696_ = 6;
v___x_3697_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3696_);
if (v___x_3697_ == 0)
{
uint8_t v___x_3698_; uint8_t v___x_3699_;
v___x_3698_ = 7;
v___x_3699_ = lean_uint8_dec_eq(v_rawEventKind_3658_, v___x_3698_);
if (v___x_3699_ == 0)
{
uint32_t v___x_3700_;
v___x_3700_ = 2049;
v___y_3675_ = v___x_3700_;
goto v___jp_3674_;
}
else
{
uint32_t v___x_3701_;
v___x_3701_ = 3338;
v___y_3675_ = v___x_3701_;
goto v___jp_3674_;
}
}
else
{
uint32_t v___x_3702_;
v___x_3702_ = 3337;
v___y_3675_ = v___x_3702_;
goto v___jp_3674_;
}
}
else
{
uint32_t v___x_3703_;
v___x_3703_ = 2312;
v___y_3675_ = v___x_3703_;
goto v___jp_3674_;
}
}
else
{
uint8_t v___x_3704_;
v___x_3704_ = lean_uint8_dec_eq(v_isCompleted_3659_, v___x_3687_);
if (v___x_3704_ == 0)
{
uint32_t v___x_3705_;
v___x_3705_ = 3335;
v___y_3675_ = v___x_3705_;
goto v___jp_3674_;
}
else
{
uint32_t v___x_3706_;
v___x_3706_ = 3334;
v___y_3675_ = v___x_3706_;
goto v___jp_3674_;
}
}
}
else
{
uint8_t v___x_3707_;
v___x_3707_ = lean_uint8_dec_eq(v_hasNonEmptyText_3660_, v___x_3687_);
if (v___x_3707_ == 0)
{
uint32_t v___x_3708_;
v___x_3708_ = 2049;
v___y_3675_ = v___x_3708_;
goto v___jp_3674_;
}
else
{
uint32_t v___x_3709_;
v___x_3709_ = 3333;
v___y_3675_ = v___x_3709_;
goto v___jp_3674_;
}
}
}
else
{
uint8_t v___x_3710_;
v___x_3710_ = lean_uint8_dec_eq(v_hasNonEmptyText_3660_, v___x_3687_);
if (v___x_3710_ == 0)
{
uint32_t v___x_3711_;
v___x_3711_ = 2049;
v___y_3675_ = v___x_3711_;
goto v___jp_3674_;
}
else
{
uint32_t v___x_3712_;
v___x_3712_ = 2820;
v___y_3675_ = v___x_3712_;
goto v___jp_3674_;
}
}
}
else
{
uint32_t v___x_3713_;
v___x_3713_ = 2307;
v___y_3675_ = v___x_3713_;
goto v___jp_3674_;
}
}
else
{
uint32_t v___x_3714_;
v___x_3714_ = 2306;
v___y_3675_ = v___x_3714_;
goto v___jp_3674_;
}
}
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_transcript_reduce_step(uint64_t v_lastAppliedSeq_3806_, uint64_t v_incomingSeq_3807_, uint8_t v_thinkingOpen_3808_, uint8_t v_normalizedAction_3809_, uint8_t v_isReplayFromLog_3810_){
_start:
{
uint32_t v___y_3812_; uint32_t v___y_3813_; uint32_t v___y_3820_; uint32_t v___y_3826_; uint8_t v_seqAdvances_3831_; uint64_t v___y_3833_;
v_seqAdvances_3831_ = lean_uint64_dec_lt(v_lastAppliedSeq_3806_, v_incomingSeq_3807_);
if (v_seqAdvances_3831_ == 0)
{
v___y_3833_ = v_lastAppliedSeq_3806_;
goto v___jp_3832_;
}
else
{
v___y_3833_ = v_incomingSeq_3807_;
goto v___jp_3832_;
}
v___jp_3811_:
{
uint64_t v___x_3814_; uint64_t v___x_3815_; uint64_t v___x_3816_; uint64_t v___x_3817_; uint64_t v___x_3818_;
v___x_3814_ = lean_uint32_to_uint64(v___y_3813_);
v___x_3815_ = lean_uint32_to_uint64(v___y_3812_);
v___x_3816_ = 32ULL;
v___x_3817_ = lean_uint64_shift_left(v___x_3815_, v___x_3816_);
v___x_3818_ = lean_uint64_lor(v___x_3814_, v___x_3817_);
return v___x_3818_;
}
v___jp_3819_:
{
uint8_t v___x_3821_; uint8_t v___x_3822_;
v___x_3821_ = 1;
v___x_3822_ = lean_uint8_dec_eq(v_thinkingOpen_3808_, v___x_3821_);
if (v___x_3822_ == 0)
{
uint32_t v___x_3823_;
v___x_3823_ = 258;
v___y_3812_ = v___y_3820_;
v___y_3813_ = v___x_3823_;
goto v___jp_3811_;
}
else
{
uint32_t v___x_3824_;
v___x_3824_ = 1282;
v___y_3812_ = v___y_3820_;
v___y_3813_ = v___x_3824_;
goto v___jp_3811_;
}
}
v___jp_3825_:
{
uint8_t v___x_3827_; uint8_t v___x_3828_;
v___x_3827_ = 1;
v___x_3828_ = lean_uint8_dec_eq(v_thinkingOpen_3808_, v___x_3827_);
if (v___x_3828_ == 0)
{
uint32_t v___x_3829_;
v___x_3829_ = 259;
v___y_3812_ = v___y_3826_;
v___y_3813_ = v___x_3829_;
goto v___jp_3811_;
}
else
{
uint32_t v___x_3830_;
v___x_3830_ = 771;
v___y_3812_ = v___y_3826_;
v___y_3813_ = v___x_3830_;
goto v___jp_3811_;
}
}
v___jp_3832_:
{
uint32_t v_nextSeq32_3834_;
v_nextSeq32_3834_ = lean_uint64_to_uint32(v___y_3833_);
if (v_seqAdvances_3831_ == 0)
{
uint8_t v___x_3835_; uint8_t v___x_3836_;
v___x_3835_ = 1;
v___x_3836_ = lean_uint8_dec_eq(v_thinkingOpen_3808_, v___x_3835_);
if (v___x_3836_ == 0)
{
uint32_t v___x_3837_;
v___x_3837_ = 0;
v___y_3812_ = v_nextSeq32_3834_;
v___y_3813_ = v___x_3837_;
goto v___jp_3811_;
}
else
{
uint32_t v___x_3838_;
v___x_3838_ = 512;
v___y_3812_ = v_nextSeq32_3834_;
v___y_3813_ = v___x_3838_;
goto v___jp_3811_;
}
}
else
{
uint8_t v___x_3839_; uint8_t v___x_3840_;
v___x_3839_ = 4;
v___x_3840_ = lean_uint8_dec_eq(v_normalizedAction_3809_, v___x_3839_);
if (v___x_3840_ == 0)
{
uint8_t v___x_3841_; uint8_t v___x_3842_;
v___x_3841_ = 5;
v___x_3842_ = lean_uint8_dec_eq(v_normalizedAction_3809_, v___x_3841_);
if (v___x_3842_ == 0)
{
uint8_t v___x_3843_; uint8_t v___x_3844_;
v___x_3843_ = 6;
v___x_3844_ = lean_uint8_dec_eq(v_normalizedAction_3809_, v___x_3843_);
if (v___x_3844_ == 0)
{
uint8_t v___x_3845_; uint8_t v___x_3846_;
v___x_3845_ = 7;
v___x_3846_ = lean_uint8_dec_eq(v_normalizedAction_3809_, v___x_3845_);
if (v___x_3846_ == 0)
{
uint8_t v___x_3847_; uint8_t v___x_3848_;
v___x_3847_ = 9;
v___x_3848_ = lean_uint8_dec_eq(v_normalizedAction_3809_, v___x_3847_);
if (v___x_3848_ == 0)
{
uint8_t v___x_3849_; uint8_t v___x_3850_;
v___x_3849_ = 10;
v___x_3850_ = lean_uint8_dec_eq(v_normalizedAction_3809_, v___x_3849_);
if (v___x_3850_ == 0)
{
uint8_t v___x_3851_; uint8_t v___x_3852_;
v___x_3851_ = 2;
v___x_3852_ = lean_uint8_dec_eq(v_normalizedAction_3809_, v___x_3851_);
if (v___x_3852_ == 0)
{
uint8_t v___x_3853_; uint8_t v___x_3854_;
v___x_3853_ = 3;
v___x_3854_ = lean_uint8_dec_eq(v_normalizedAction_3809_, v___x_3853_);
if (v___x_3854_ == 0)
{
uint8_t v___x_3855_; uint8_t v___x_3856_;
v___x_3855_ = 8;
v___x_3856_ = lean_uint8_dec_eq(v_normalizedAction_3809_, v___x_3855_);
if (v___x_3856_ == 0)
{
uint8_t v___x_3857_; uint8_t v___x_3858_;
v___x_3857_ = 1;
v___x_3858_ = lean_uint8_dec_eq(v_thinkingOpen_3808_, v___x_3857_);
if (v___x_3858_ == 0)
{
uint32_t v___x_3859_;
v___x_3859_ = 0;
v___y_3812_ = v_nextSeq32_3834_;
v___y_3813_ = v___x_3859_;
goto v___jp_3811_;
}
else
{
uint32_t v___x_3860_;
v___x_3860_ = 512;
v___y_3812_ = v_nextSeq32_3834_;
v___y_3813_ = v___x_3860_;
goto v___jp_3811_;
}
}
else
{
v___y_3826_ = v_nextSeq32_3834_;
goto v___jp_3825_;
}
}
else
{
v___y_3826_ = v_nextSeq32_3834_;
goto v___jp_3825_;
}
}
else
{
v___y_3826_ = v_nextSeq32_3834_;
goto v___jp_3825_;
}
}
else
{
v___y_3820_ = v_nextSeq32_3834_;
goto v___jp_3819_;
}
}
else
{
v___y_3820_ = v_nextSeq32_3834_;
goto v___jp_3819_;
}
}
else
{
v___y_3820_ = v_nextSeq32_3834_;
goto v___jp_3819_;
}
}
else
{
v___y_3820_ = v_nextSeq32_3834_;
goto v___jp_3819_;
}
}
else
{
v___y_3820_ = v_nextSeq32_3834_;
goto v___jp_3819_;
}
}
else
{
uint32_t v___x_3861_;
v___x_3861_ = 769;
v___y_3812_ = v_nextSeq32_3834_;
v___y_3813_ = v___x_3861_;
goto v___jp_3811_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_cursor_page_step(uint64_t v_sinceSeq_3874_, uint64_t v_beforeSeq_3875_, uint64_t v_itemSeq_3876_, uint32_t v_hasSinceCursor_3877_, uint32_t v_hasBeforeCursor_3878_, uint32_t v_isPartialResponse_3879_, uint32_t v_existingCount_3880_){
_start:
{
uint32_t v___y_3882_; uint32_t v___y_3883_; uint32_t v___x_3889_; uint32_t v___y_3891_; uint8_t v___y_3894_; uint8_t v___y_3895_; uint32_t v___y_3896_; uint32_t v___y_3904_; uint8_t v___y_3905_; uint8_t v___y_3906_; uint8_t v___y_3910_; uint32_t v___y_3911_; uint8_t v___y_3912_; uint8_t v___y_3913_; uint32_t v___y_3915_; uint8_t v___y_3916_; uint8_t v___y_3917_; uint8_t v___y_3921_; uint8_t v___x_3927_;
v___x_3889_ = 1;
v___x_3927_ = lean_uint32_dec_eq(v_hasSinceCursor_3877_, v___x_3889_);
if (v___x_3927_ == 0)
{
goto v___jp_3925_;
}
else
{
uint8_t v___x_3928_;
v___x_3928_ = lean_uint32_dec_eq(v_hasBeforeCursor_3878_, v___x_3889_);
if (v___x_3928_ == 0)
{
goto v___jp_3925_;
}
else
{
uint8_t v___x_3929_;
v___x_3929_ = lean_uint64_dec_le(v_beforeSeq_3875_, v_sinceSeq_3874_);
if (v___x_3929_ == 0)
{
goto v___jp_3925_;
}
else
{
uint8_t v___x_3930_;
v___x_3930_ = 0;
v___y_3921_ = v___x_3930_;
goto v___jp_3920_;
}
}
}
v___jp_3881_:
{
uint64_t v___x_3884_; uint64_t v___x_3885_; uint64_t v___x_3886_; uint64_t v___x_3887_; uint64_t v___x_3888_;
v___x_3884_ = lean_uint32_to_uint64(v___y_3882_);
v___x_3885_ = lean_uint32_to_uint64(v___y_3883_);
v___x_3886_ = 32ULL;
v___x_3887_ = lean_uint64_shift_left(v___x_3885_, v___x_3886_);
v___x_3888_ = lean_uint64_lor(v___x_3884_, v___x_3887_);
return v___x_3888_;
}
v___jp_3890_:
{
uint32_t v___x_3892_;
v___x_3892_ = lean_uint32_add(v_existingCount_3880_, v___x_3889_);
v___y_3882_ = v___y_3891_;
v___y_3883_ = v___x_3892_;
goto v___jp_3881_;
}
v___jp_3893_:
{
if (v___y_3895_ == 0)
{
uint32_t v___x_3897_; uint32_t v___x_3898_;
v___x_3897_ = 512;
v___x_3898_ = lean_uint32_lor(v___x_3897_, v___y_3896_);
if (v___y_3894_ == 0)
{
v___y_3882_ = v___x_3898_;
v___y_3883_ = v_existingCount_3880_;
goto v___jp_3881_;
}
else
{
v___y_3891_ = v___x_3898_;
goto v___jp_3890_;
}
}
else
{
if (v___y_3894_ == 0)
{
uint32_t v___x_3899_; uint32_t v___x_3900_;
v___x_3899_ = 514;
v___x_3900_ = lean_uint32_lor(v___x_3899_, v___y_3896_);
v___y_3882_ = v___x_3900_;
v___y_3883_ = v_existingCount_3880_;
goto v___jp_3881_;
}
else
{
uint32_t v___x_3901_; uint32_t v___x_3902_;
v___x_3901_ = 769;
v___x_3902_ = lean_uint32_lor(v___x_3901_, v___y_3896_);
v___y_3891_ = v___x_3902_;
goto v___jp_3890_;
}
}
}
v___jp_3903_:
{
uint8_t v___x_3907_;
v___x_3907_ = lean_uint32_dec_eq(v_isPartialResponse_3879_, v___x_3889_);
if (v___x_3907_ == 0)
{
v___y_3894_ = v___y_3906_;
v___y_3895_ = v___y_3905_;
v___y_3896_ = v___y_3904_;
goto v___jp_3893_;
}
else
{
uint32_t v___x_3908_;
v___x_3908_ = 1024;
v___y_3894_ = v___y_3906_;
v___y_3895_ = v___y_3905_;
v___y_3896_ = v___x_3908_;
goto v___jp_3893_;
}
}
v___jp_3909_:
{
if (v___y_3912_ == 0)
{
v___y_3904_ = v___y_3911_;
v___y_3905_ = v___y_3912_;
v___y_3906_ = v___y_3912_;
goto v___jp_3903_;
}
else
{
if (v___y_3910_ == 0)
{
v___y_3904_ = v___y_3911_;
v___y_3905_ = v___y_3912_;
v___y_3906_ = v___y_3910_;
goto v___jp_3903_;
}
else
{
v___y_3904_ = v___y_3911_;
v___y_3905_ = v___y_3912_;
v___y_3906_ = v___y_3913_;
goto v___jp_3903_;
}
}
}
v___jp_3914_:
{
uint8_t v___x_3918_;
v___x_3918_ = lean_uint32_dec_eq(v_hasBeforeCursor_3878_, v___y_3915_);
if (v___x_3918_ == 0)
{
uint8_t v___x_3919_;
v___x_3919_ = lean_uint64_dec_lt(v_itemSeq_3876_, v_beforeSeq_3875_);
v___y_3910_ = v___y_3917_;
v___y_3911_ = v___y_3915_;
v___y_3912_ = v___y_3916_;
v___y_3913_ = v___x_3919_;
goto v___jp_3909_;
}
else
{
v___y_3910_ = v___y_3917_;
v___y_3911_ = v___y_3915_;
v___y_3912_ = v___y_3916_;
v___y_3913_ = v___x_3918_;
goto v___jp_3909_;
}
}
v___jp_3920_:
{
uint32_t v___x_3922_; uint8_t v___x_3923_;
v___x_3922_ = 0;
v___x_3923_ = lean_uint32_dec_eq(v_hasSinceCursor_3877_, v___x_3922_);
if (v___x_3923_ == 0)
{
uint8_t v___x_3924_;
v___x_3924_ = lean_uint64_dec_lt(v_sinceSeq_3874_, v_itemSeq_3876_);
v___y_3915_ = v___x_3922_;
v___y_3916_ = v___y_3921_;
v___y_3917_ = v___x_3924_;
goto v___jp_3914_;
}
else
{
v___y_3915_ = v___x_3922_;
v___y_3916_ = v___y_3921_;
v___y_3917_ = v___x_3923_;
goto v___jp_3914_;
}
}
v___jp_3925_:
{
uint8_t v___x_3926_;
v___x_3926_ = 1;
v___y_3921_ = v___x_3926_;
goto v___jp_3920_;
}
}
}

LEAN_EXPORT uint64_t orb_sidebar_merge_step(uint32_t v_existingIdOrd_3947_, uint32_t v_incomingIdOrd_3948_, uint64_t v_existingUpdatedAtMs_3949_, uint64_t v_incomingUpdatedAtMs_3950_, uint8_t v_incomingSupersededOrArchived_3951_, uint8_t v_isPartialPage_3952_){
_start:
{
uint32_t v___y_3954_; uint32_t v___y_3955_; uint32_t v___y_3962_; uint32_t v___x_3964_; uint8_t v___y_3966_; uint8_t v___y_3967_; uint32_t v___y_3968_; uint8_t v___y_3970_; uint32_t v___y_3971_; uint8_t v___y_3972_; uint32_t v___y_3973_; uint8_t v___y_3976_; uint32_t v___y_3977_; uint8_t v___y_3978_; uint32_t v___y_3979_; uint8_t v___y_3982_; uint8_t v___y_3983_; uint8_t v___y_3984_; uint32_t v___y_3985_; uint8_t v___y_3994_; uint8_t v___x_3999_;
v___x_3964_ = 0;
v___x_3999_ = lean_uint32_dec_eq(v_existingIdOrd_3947_, v___x_3964_);
if (v___x_3999_ == 0)
{
uint8_t v___x_4000_;
v___x_4000_ = lean_uint32_dec_eq(v_existingIdOrd_3947_, v_incomingIdOrd_3948_);
v___y_3994_ = v___x_4000_;
goto v___jp_3993_;
}
else
{
uint8_t v___x_4001_;
v___x_4001_ = 0;
v___y_3994_ = v___x_4001_;
goto v___jp_3993_;
}
v___jp_3953_:
{
uint64_t v___x_3956_; uint64_t v___x_3957_; uint64_t v___x_3958_; uint64_t v___x_3959_; uint64_t v___x_3960_;
v___x_3956_ = lean_uint32_to_uint64(v___y_3954_);
v___x_3957_ = lean_uint32_to_uint64(v___y_3955_);
v___x_3958_ = 32ULL;
v___x_3959_ = lean_uint64_shift_left(v___x_3957_, v___x_3958_);
v___x_3960_ = lean_uint64_lor(v___x_3956_, v___x_3959_);
return v___x_3960_;
}
v___jp_3961_:
{
uint32_t v___x_3963_;
v___x_3963_ = 1;
v___y_3954_ = v___y_3962_;
v___y_3955_ = v___x_3963_;
goto v___jp_3953_;
}
v___jp_3965_:
{
if (v___y_3967_ == 0)
{
if (v___y_3966_ == 0)
{
v___y_3962_ = v___y_3968_;
goto v___jp_3961_;
}
else
{
v___y_3954_ = v___y_3968_;
v___y_3955_ = v___x_3964_;
goto v___jp_3953_;
}
}
else
{
v___y_3954_ = v___y_3968_;
v___y_3955_ = v___x_3964_;
goto v___jp_3953_;
}
}
v___jp_3969_:
{
uint32_t v___x_3974_;
v___x_3974_ = lean_uint32_lor(v___y_3973_, v___y_3971_);
v___y_3966_ = v___y_3970_;
v___y_3967_ = v___y_3972_;
v___y_3968_ = v___x_3974_;
goto v___jp_3965_;
}
v___jp_3975_:
{
uint32_t v___x_3980_;
v___x_3980_ = lean_uint32_lor(v___y_3979_, v___y_3977_);
v___y_3966_ = v___y_3976_;
v___y_3967_ = v___y_3978_;
v___y_3968_ = v___x_3980_;
goto v___jp_3965_;
}
v___jp_3981_:
{
uint8_t v___x_3986_;
v___x_3986_ = lean_uint8_dec_eq(v_incomingSupersededOrArchived_3951_, v___y_3983_);
if (v___x_3986_ == 0)
{
if (v___y_3982_ == 0)
{
uint32_t v___x_3987_; uint32_t v___x_3988_;
v___x_3987_ = 1795;
v___x_3988_ = lean_uint32_lor(v___x_3987_, v___y_3985_);
v___y_3962_ = v___x_3988_;
goto v___jp_3961_;
}
else
{
if (v___y_3984_ == 0)
{
uint32_t v___x_3989_;
v___x_3989_ = 1282;
v___y_3970_ = v___y_3982_;
v___y_3971_ = v___y_3985_;
v___y_3972_ = v___x_3986_;
v___y_3973_ = v___x_3989_;
goto v___jp_3969_;
}
else
{
uint32_t v___x_3990_;
v___x_3990_ = 1281;
v___y_3970_ = v___y_3982_;
v___y_3971_ = v___y_3985_;
v___y_3972_ = v___x_3986_;
v___y_3973_ = v___x_3990_;
goto v___jp_3969_;
}
}
}
else
{
if (v___y_3982_ == 0)
{
uint32_t v___x_3991_;
v___x_3991_ = 1024;
v___y_3976_ = v___y_3982_;
v___y_3977_ = v___y_3985_;
v___y_3978_ = v___x_3986_;
v___y_3979_ = v___x_3991_;
goto v___jp_3975_;
}
else
{
uint32_t v___x_3992_;
v___x_3992_ = 1028;
v___y_3976_ = v___y_3982_;
v___y_3977_ = v___y_3985_;
v___y_3978_ = v___x_3986_;
v___y_3979_ = v___x_3992_;
goto v___jp_3975_;
}
}
}
v___jp_3993_:
{
uint8_t v_incomingNewer_3995_; uint8_t v___x_3996_; uint8_t v___x_3997_;
v_incomingNewer_3995_ = lean_uint64_dec_le(v_existingUpdatedAtMs_3949_, v_incomingUpdatedAtMs_3950_);
v___x_3996_ = 1;
v___x_3997_ = lean_uint8_dec_eq(v_isPartialPage_3952_, v___x_3996_);
if (v___x_3997_ == 0)
{
v___y_3982_ = v___y_3994_;
v___y_3983_ = v___x_3996_;
v___y_3984_ = v_incomingNewer_3995_;
v___y_3985_ = v___x_3964_;
goto v___jp_3981_;
}
else
{
uint32_t v___x_3998_;
v___x_3998_ = 2048;
v___y_3982_ = v___y_3994_;
v___y_3983_ = v___x_3996_;
v___y_3984_ = v_incomingNewer_3995_;
v___y_3985_ = v___x_3998_;
goto v___jp_3981_;
}
}
}
}

LEAN_EXPORT uint64_t orb_scroll_epoch_step(uint32_t v_layoutEpoch_4016_, uint32_t v_lastCorrectedEpoch_4017_, uint8_t v_correctionsInEpoch_4018_, uint8_t v_isPinnedToBottom_4019_, uint8_t v_userIsDragging_4020_, uint32_t v_targetScrollTopPx_4021_, uint32_t v_currentScrollTopPx_4022_){
_start:
{
uint32_t v___y_4024_; uint32_t v___y_4025_; uint8_t v___y_4036_; uint8_t v___y_4038_; uint8_t v___y_4039_; uint8_t v___y_4046_; uint8_t v_newEpoch_4050_;
v_newEpoch_4050_ = lean_uint32_dec_lt(v_lastCorrectedEpoch_4017_, v_layoutEpoch_4016_);
if (v_newEpoch_4050_ == 0)
{
uint8_t v___x_4051_; uint8_t v___x_4052_;
v___x_4051_ = 0;
v___x_4052_ = lean_uint8_dec_lt(v___x_4051_, v_correctionsInEpoch_4018_);
v___y_4046_ = v___x_4052_;
goto v___jp_4045_;
}
else
{
uint8_t v___x_4053_;
v___x_4053_ = 0;
v___y_4046_ = v___x_4053_;
goto v___jp_4045_;
}
v___jp_4023_:
{
uint64_t v___x_4026_; uint64_t v___x_4027_; uint64_t v___x_4028_; uint64_t v___x_4029_; uint64_t v___x_4030_;
v___x_4026_ = lean_uint32_to_uint64(v___y_4024_);
v___x_4027_ = lean_uint32_to_uint64(v___y_4025_);
v___x_4028_ = 32ULL;
v___x_4029_ = lean_uint64_shift_left(v___x_4027_, v___x_4028_);
v___x_4030_ = lean_uint64_lor(v___x_4026_, v___x_4029_);
return v___x_4030_;
}
v___jp_4031_:
{
uint32_t v___x_4032_;
v___x_4032_ = 0;
v___y_4024_ = v___x_4032_;
v___y_4025_ = v_currentScrollTopPx_4022_;
goto v___jp_4023_;
}
v___jp_4033_:
{
uint32_t v___x_4034_;
v___x_4034_ = 1026;
v___y_4024_ = v___x_4034_;
v___y_4025_ = v_currentScrollTopPx_4022_;
goto v___jp_4023_;
}
v___jp_4035_:
{
if (v___y_4036_ == 0)
{
goto v___jp_4031_;
}
else
{
goto v___jp_4033_;
}
}
v___jp_4037_:
{
uint8_t v___x_4040_; uint8_t v___x_4041_;
v___x_4040_ = 1;
v___x_4041_ = lean_uint8_dec_eq(v_isPinnedToBottom_4019_, v___x_4040_);
if (v___x_4041_ == 0)
{
v___y_4036_ = v___y_4038_;
goto v___jp_4035_;
}
else
{
uint8_t v___x_4042_; uint8_t v___x_4043_;
v___x_4042_ = 0;
v___x_4043_ = lean_uint8_dec_eq(v_userIsDragging_4020_, v___x_4042_);
if (v___x_4043_ == 0)
{
v___y_4036_ = v___y_4038_;
goto v___jp_4035_;
}
else
{
if (v___y_4038_ == 0)
{
if (v___y_4039_ == 0)
{
goto v___jp_4031_;
}
else
{
uint32_t v___x_4044_;
v___x_4044_ = 1281;
v___y_4024_ = v___x_4044_;
v___y_4025_ = v_targetScrollTopPx_4021_;
goto v___jp_4023_;
}
}
else
{
goto v___jp_4033_;
}
}
}
}
v___jp_4045_:
{
uint8_t v___x_4047_;
v___x_4047_ = lean_uint32_dec_eq(v_targetScrollTopPx_4021_, v_currentScrollTopPx_4022_);
if (v___x_4047_ == 0)
{
uint8_t v___x_4048_;
v___x_4048_ = 1;
v___y_4038_ = v___y_4046_;
v___y_4039_ = v___x_4048_;
goto v___jp_4037_;
}
else
{
uint8_t v___x_4049_;
v___x_4049_ = 0;
v___y_4038_ = v___y_4046_;
v___y_4039_ = v___x_4049_;
goto v___jp_4037_;
}
}
}
}

LEAN_EXPORT uint64_t orb_client_parity_step(uint8_t v_clientTarget_4070_, uint32_t v_wireSchemaId_4071_, uint32_t v_transcriptSeq_4072_, uint32_t v_markdownBlocksCount_4073_, uint32_t v_sendQueueDepth_4074_, uint8_t v_scrollCorrectedInEpoch_4075_){
_start:
{
uint32_t v___y_4077_; uint32_t v___y_4078_; uint32_t v___y_4087_; uint8_t v___x_4094_; uint8_t v_validTarget_4095_; uint8_t v___y_4097_; uint32_t v___x_4102_; uint8_t v___x_4103_;
v___x_4094_ = 3;
v_validTarget_4095_ = lean_uint8_dec_le(v_clientTarget_4070_, v___x_4094_);
v___x_4102_ = 1;
v___x_4103_ = lean_uint32_dec_le(v___x_4102_, v_wireSchemaId_4071_);
if (v___x_4103_ == 0)
{
v___y_4097_ = v___x_4103_;
goto v___jp_4096_;
}
else
{
uint32_t v___x_4104_; uint8_t v___x_4105_;
v___x_4104_ = 2;
v___x_4105_ = lean_uint32_dec_le(v_wireSchemaId_4071_, v___x_4104_);
v___y_4097_ = v___x_4105_;
goto v___jp_4096_;
}
v___jp_4076_:
{
uint64_t v___x_4079_; uint64_t v___x_4080_; uint64_t v___x_4081_; uint64_t v___x_4082_; uint64_t v___x_4083_;
v___x_4079_ = lean_uint32_to_uint64(v___y_4077_);
v___x_4080_ = lean_uint32_to_uint64(v___y_4078_);
v___x_4081_ = 32ULL;
v___x_4082_ = lean_uint64_shift_left(v___x_4080_, v___x_4081_);
v___x_4083_ = lean_uint64_lor(v___x_4079_, v___x_4082_);
return v___x_4083_;
}
v___jp_4084_:
{
uint32_t v___x_4085_;
v___x_4085_ = 0;
v___y_4077_ = v___x_4085_;
v___y_4078_ = v___x_4085_;
goto v___jp_4076_;
}
v___jp_4086_:
{
uint32_t v___x_4088_; uint32_t v___x_4089_; uint32_t v___x_4090_; uint32_t v___x_4091_; uint32_t v___x_4092_; uint32_t v___x_4093_;
v___x_4088_ = 16;
v___x_4089_ = lean_uint32_shift_left(v_markdownBlocksCount_4073_, v___x_4088_);
v___x_4090_ = lean_uint32_xor(v_transcriptSeq_4072_, v___x_4089_);
v___x_4091_ = 24;
v___x_4092_ = lean_uint32_shift_left(v_sendQueueDepth_4074_, v___x_4091_);
v___x_4093_ = lean_uint32_xor(v___x_4090_, v___x_4092_);
v___y_4077_ = v___y_4087_;
v___y_4078_ = v___x_4093_;
goto v___jp_4076_;
}
v___jp_4096_:
{
if (v_validTarget_4095_ == 0)
{
goto v___jp_4084_;
}
else
{
if (v___y_4097_ == 0)
{
goto v___jp_4084_;
}
else
{
uint8_t v___x_4098_; uint8_t v___x_4099_;
v___x_4098_ = 1;
v___x_4099_ = lean_uint8_dec_eq(v_scrollCorrectedInEpoch_4075_, v___x_4098_);
if (v___x_4099_ == 0)
{
uint32_t v___x_4100_;
v___x_4100_ = 257;
v___y_4087_ = v___x_4100_;
goto v___jp_4086_;
}
else
{
uint32_t v___x_4101_;
v___x_4101_ = 769;
v___y_4087_ = v___x_4101_;
goto v___jp_4086_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_verify_approval(uint8_t v_signed_4384_, uint8_t v_owned_4385_, uint8_t v_pending_4386_, uint8_t v_unexpired_4387_, uint8_t v_unchanged_4388_, uint8_t v_risk_4389_, uint8_t v_confirmed_4390_){
_start:
{
uint8_t v___x_4391_; uint8_t v___x_4392_;
v___x_4391_ = 1;
v___x_4392_ = lean_uint8_dec_eq(v_signed_4384_, v___x_4391_);
if (v___x_4392_ == 0)
{
uint8_t v___x_4393_;
v___x_4393_ = 0;
return v___x_4393_;
}
else
{
uint8_t v___x_4394_;
v___x_4394_ = lean_uint8_dec_eq(v_owned_4385_, v___x_4391_);
if (v___x_4394_ == 0)
{
uint8_t v___x_4395_;
v___x_4395_ = 0;
return v___x_4395_;
}
else
{
uint8_t v___x_4396_;
v___x_4396_ = lean_uint8_dec_eq(v_pending_4386_, v___x_4391_);
if (v___x_4396_ == 0)
{
uint8_t v___x_4397_;
v___x_4397_ = 0;
return v___x_4397_;
}
else
{
uint8_t v___x_4398_;
v___x_4398_ = lean_uint8_dec_eq(v_unexpired_4387_, v___x_4391_);
if (v___x_4398_ == 0)
{
uint8_t v___x_4399_;
v___x_4399_ = 0;
return v___x_4399_;
}
else
{
uint8_t v___x_4400_;
v___x_4400_ = lean_uint8_dec_eq(v_unchanged_4388_, v___x_4391_);
if (v___x_4400_ == 0)
{
uint8_t v___x_4401_;
v___x_4401_ = 0;
return v___x_4401_;
}
else
{
uint8_t v___x_4402_; uint8_t v___x_4403_;
v___x_4402_ = 2;
v___x_4403_ = lean_uint8_dec_lt(v_risk_4389_, v___x_4402_);
if (v___x_4403_ == 0)
{
uint8_t v___x_4404_;
v___x_4404_ = lean_uint8_dec_eq(v_confirmed_4390_, v___x_4391_);
if (v___x_4404_ == 0)
{
uint8_t v___x_4405_;
v___x_4405_ = 0;
return v___x_4405_;
}
else
{
return v___x_4391_;
}
}
else
{
return v___x_4391_;
}
}
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_node_gc_step(uint64_t v_freeBytes_4422_, uint64_t v_floorBytes_4423_, uint64_t v_emergencyFloorBytes_4424_, uint64_t v_agedScratchBytes_4425_, uint64_t v_freshScratchBytes_4426_, uint64_t v_coldCacheBytes_4427_, uint64_t v_hotCacheBytes_4428_){
_start:
{
uint32_t v___y_4430_; uint32_t v___y_4431_; uint32_t v___y_4438_; uint8_t v___y_4439_; uint32_t v___y_4440_; uint32_t v___y_4445_; uint8_t v___y_4446_; uint8_t v___y_4447_; uint32_t v___y_4448_; uint8_t v___y_4453_; uint8_t v___y_4454_; uint8_t v___y_4455_; uint32_t v___y_4456_; uint32_t v___y_4457_; uint8_t v___y_4462_; uint32_t v___y_4463_; uint8_t v___y_4464_; uint8_t v___y_4465_; uint32_t v___y_4466_; uint8_t v___y_4471_; uint8_t v___y_4472_; uint8_t v___y_4473_; uint8_t v___y_4474_; uint32_t v___y_4475_; uint8_t v___y_4481_; uint8_t v___y_4482_; uint8_t v___y_4483_; uint8_t v___y_4484_; uint8_t v___y_4487_; uint8_t v___y_4488_; uint8_t v___y_4489_; uint8_t v___y_4490_; uint8_t v_underFloor_4492_;
v_underFloor_4492_ = lean_uint64_dec_lt(v_freeBytes_4422_, v_floorBytes_4423_);
if (v_underFloor_4492_ == 0)
{
uint64_t v___x_4493_;
v___x_4493_ = 309237645312ULL;
return v___x_4493_;
}
else
{
uint8_t v___x_4494_; uint8_t v_emerg_4495_; uint8_t v___y_4497_; uint64_t v___y_4498_; uint8_t v___y_4499_; uint8_t v___y_4500_; uint8_t v___y_4501_; uint64_t v___y_4507_; uint64_t v___y_4508_; uint64_t v___y_4509_; uint64_t v___y_4516_; uint64_t v___y_4517_; uint64_t v___y_4522_; uint64_t v_deficit_4526_; uint8_t v___x_4527_;
v___x_4494_ = 0;
v_emerg_4495_ = lean_uint64_dec_lt(v_freeBytes_4422_, v_emergencyFloorBytes_4424_);
v_deficit_4526_ = lean_uint64_sub(v_floorBytes_4423_, v_freeBytes_4422_);
v___x_4527_ = lean_uint64_dec_le(v_deficit_4526_, v_agedScratchBytes_4425_);
if (v___x_4527_ == 0)
{
uint64_t v___x_4528_;
v___x_4528_ = lean_uint64_sub(v_deficit_4526_, v_agedScratchBytes_4425_);
v___y_4522_ = v___x_4528_;
goto v___jp_4521_;
}
else
{
uint64_t v___x_4529_;
v___x_4529_ = 0ULL;
v___y_4522_ = v___x_4529_;
goto v___jp_4521_;
}
v___jp_4496_:
{
if (v___y_4500_ == 0)
{
if (v___y_4499_ == 0)
{
if (v___y_4501_ == 0)
{
if (v___y_4497_ == 0)
{
uint32_t v___x_4502_;
v___x_4502_ = 1;
v___y_4471_ = v___y_4497_;
v___y_4472_ = v___y_4499_;
v___y_4473_ = v___x_4494_;
v___y_4474_ = v___y_4501_;
v___y_4475_ = v___x_4502_;
goto v___jp_4470_;
}
else
{
uint32_t v___x_4503_;
v___x_4503_ = 2;
v___y_4471_ = v___y_4497_;
v___y_4472_ = v___y_4499_;
v___y_4473_ = v___x_4494_;
v___y_4474_ = v___y_4501_;
v___y_4475_ = v___x_4503_;
goto v___jp_4470_;
}
}
else
{
uint32_t v___x_4504_;
v___x_4504_ = 3;
v___y_4471_ = v___y_4497_;
v___y_4472_ = v___y_4499_;
v___y_4473_ = v___x_4494_;
v___y_4474_ = v___y_4501_;
v___y_4475_ = v___x_4504_;
goto v___jp_4470_;
}
}
else
{
v___y_4481_ = v___y_4497_;
v___y_4482_ = v___y_4499_;
v___y_4483_ = v___y_4501_;
v___y_4484_ = v___x_4494_;
goto v___jp_4480_;
}
}
else
{
if (v___y_4499_ == 0)
{
v___y_4487_ = v___y_4497_;
v___y_4488_ = v___y_4499_;
v___y_4489_ = v_underFloor_4492_;
v___y_4490_ = v___y_4501_;
goto v___jp_4486_;
}
else
{
if (v_emerg_4495_ == 0)
{
v___y_4481_ = v___y_4497_;
v___y_4482_ = v___y_4499_;
v___y_4483_ = v___y_4501_;
v___y_4484_ = v_emerg_4495_;
goto v___jp_4480_;
}
else
{
uint8_t v___x_4505_;
v___x_4505_ = lean_uint64_dec_lt(v___y_4498_, v_hotCacheBytes_4428_);
if (v___x_4505_ == 0)
{
v___y_4481_ = v___y_4497_;
v___y_4482_ = v___y_4499_;
v___y_4483_ = v___y_4501_;
v___y_4484_ = v___x_4505_;
goto v___jp_4480_;
}
else
{
v___y_4487_ = v___y_4497_;
v___y_4488_ = v___y_4499_;
v___y_4489_ = v___x_4505_;
v___y_4490_ = v___y_4501_;
goto v___jp_4486_;
}
}
}
}
}
v___jp_4506_:
{
uint8_t v_unrecoverable_4510_; uint64_t v___x_4511_; uint8_t v_evictCold_4512_; uint8_t v_hasRem2_4513_; uint8_t v_hasRem3_4514_;
v_unrecoverable_4510_ = lean_uint64_dec_lt(v_hotCacheBytes_4428_, v___y_4509_);
v___x_4511_ = 0ULL;
v_evictCold_4512_ = lean_uint64_dec_lt(v___x_4511_, v___y_4508_);
v_hasRem2_4513_ = lean_uint64_dec_lt(v___x_4511_, v___y_4507_);
v_hasRem3_4514_ = lean_uint64_dec_lt(v___x_4511_, v___y_4509_);
if (v_hasRem2_4513_ == 0)
{
v___y_4497_ = v_evictCold_4512_;
v___y_4498_ = v___x_4511_;
v___y_4499_ = v_unrecoverable_4510_;
v___y_4500_ = v_hasRem3_4514_;
v___y_4501_ = v_emerg_4495_;
goto v___jp_4496_;
}
else
{
v___y_4497_ = v_evictCold_4512_;
v___y_4498_ = v___x_4511_;
v___y_4499_ = v_unrecoverable_4510_;
v___y_4500_ = v_hasRem3_4514_;
v___y_4501_ = v_underFloor_4492_;
goto v___jp_4496_;
}
}
v___jp_4515_:
{
uint8_t v___x_4518_;
v___x_4518_ = lean_uint64_dec_le(v___y_4517_, v_freshScratchBytes_4426_);
if (v___x_4518_ == 0)
{
uint64_t v___x_4519_;
v___x_4519_ = lean_uint64_sub(v___y_4517_, v_freshScratchBytes_4426_);
v___y_4507_ = v___y_4517_;
v___y_4508_ = v___y_4516_;
v___y_4509_ = v___x_4519_;
goto v___jp_4506_;
}
else
{
uint64_t v___x_4520_;
v___x_4520_ = 0ULL;
v___y_4507_ = v___y_4517_;
v___y_4508_ = v___y_4516_;
v___y_4509_ = v___x_4520_;
goto v___jp_4506_;
}
}
v___jp_4521_:
{
uint8_t v___x_4523_;
v___x_4523_ = lean_uint64_dec_le(v___y_4522_, v_coldCacheBytes_4427_);
if (v___x_4523_ == 0)
{
uint64_t v___x_4524_;
v___x_4524_ = lean_uint64_sub(v___y_4522_, v_coldCacheBytes_4427_);
v___y_4516_ = v___y_4522_;
v___y_4517_ = v___x_4524_;
goto v___jp_4515_;
}
else
{
uint64_t v___x_4525_;
v___x_4525_ = 0ULL;
v___y_4516_ = v___y_4522_;
v___y_4517_ = v___x_4525_;
goto v___jp_4515_;
}
}
}
v___jp_4429_:
{
uint64_t v___x_4432_; uint64_t v___x_4433_; uint64_t v___x_4434_; uint64_t v___x_4435_; uint64_t v___x_4436_;
v___x_4432_ = lean_uint32_to_uint64(v___y_4430_);
v___x_4433_ = lean_uint32_to_uint64(v___y_4431_);
v___x_4434_ = 32ULL;
v___x_4435_ = lean_uint64_shift_left(v___x_4433_, v___x_4434_);
v___x_4436_ = lean_uint64_lor(v___x_4432_, v___x_4435_);
return v___x_4436_;
}
v___jp_4437_:
{
uint32_t v_lo32_4441_;
v_lo32_4441_ = lean_uint32_lor(v___y_4438_, v___y_4440_);
if (v___y_4439_ == 0)
{
uint32_t v___x_4442_;
v___x_4442_ = 6;
v___y_4430_ = v_lo32_4441_;
v___y_4431_ = v___x_4442_;
goto v___jp_4429_;
}
else
{
uint32_t v___x_4443_;
v___x_4443_ = 0;
v___y_4430_ = v_lo32_4441_;
v___y_4431_ = v___x_4443_;
goto v___jp_4429_;
}
}
v___jp_4444_:
{
uint32_t v___x_4449_;
v___x_4449_ = lean_uint32_lor(v___y_4445_, v___y_4448_);
if (v___y_4446_ == 0)
{
uint32_t v___x_4450_;
v___x_4450_ = 0;
v___y_4438_ = v___x_4449_;
v___y_4439_ = v___y_4447_;
v___y_4440_ = v___x_4450_;
goto v___jp_4437_;
}
else
{
uint32_t v___x_4451_;
v___x_4451_ = 4096;
v___y_4438_ = v___x_4449_;
v___y_4439_ = v___y_4447_;
v___y_4440_ = v___x_4451_;
goto v___jp_4437_;
}
}
v___jp_4452_:
{
uint32_t v___x_4458_;
v___x_4458_ = lean_uint32_lor(v___y_4456_, v___y_4457_);
if (v___y_4454_ == 0)
{
uint32_t v___x_4459_;
v___x_4459_ = 0;
v___y_4445_ = v___x_4458_;
v___y_4446_ = v___y_4453_;
v___y_4447_ = v___y_4455_;
v___y_4448_ = v___x_4459_;
goto v___jp_4444_;
}
else
{
uint32_t v___x_4460_;
v___x_4460_ = 2048;
v___y_4445_ = v___x_4458_;
v___y_4446_ = v___y_4453_;
v___y_4447_ = v___y_4455_;
v___y_4448_ = v___x_4460_;
goto v___jp_4444_;
}
}
v___jp_4461_:
{
uint32_t v___x_4467_;
v___x_4467_ = lean_uint32_lor(v___y_4463_, v___y_4466_);
if (v___y_4465_ == 0)
{
uint32_t v___x_4468_;
v___x_4468_ = 0;
v___y_4453_ = v___y_4462_;
v___y_4454_ = v___y_4464_;
v___y_4455_ = v___y_4465_;
v___y_4456_ = v___x_4467_;
v___y_4457_ = v___x_4468_;
goto v___jp_4452_;
}
else
{
uint32_t v___x_4469_;
v___x_4469_ = 1024;
v___y_4453_ = v___y_4462_;
v___y_4454_ = v___y_4464_;
v___y_4455_ = v___y_4465_;
v___y_4456_ = v___x_4467_;
v___y_4457_ = v___x_4469_;
goto v___jp_4452_;
}
}
v___jp_4470_:
{
uint32_t v___x_4476_; uint32_t v___x_4477_;
v___x_4476_ = 256;
v___x_4477_ = lean_uint32_lor(v___y_4475_, v___x_4476_);
if (v___y_4471_ == 0)
{
uint32_t v___x_4478_;
v___x_4478_ = 0;
v___y_4462_ = v___y_4472_;
v___y_4463_ = v___x_4477_;
v___y_4464_ = v___y_4473_;
v___y_4465_ = v___y_4474_;
v___y_4466_ = v___x_4478_;
goto v___jp_4461_;
}
else
{
uint32_t v___x_4479_;
v___x_4479_ = 512;
v___y_4462_ = v___y_4472_;
v___y_4463_ = v___x_4477_;
v___y_4464_ = v___y_4473_;
v___y_4465_ = v___y_4474_;
v___y_4466_ = v___x_4479_;
goto v___jp_4461_;
}
}
v___jp_4480_:
{
uint32_t v___x_4485_;
v___x_4485_ = 5;
v___y_4471_ = v___y_4481_;
v___y_4472_ = v___y_4482_;
v___y_4473_ = v___y_4484_;
v___y_4474_ = v___y_4483_;
v___y_4475_ = v___x_4485_;
goto v___jp_4470_;
}
v___jp_4486_:
{
uint32_t v___x_4491_;
v___x_4491_ = 4;
v___y_4471_ = v___y_4487_;
v___y_4472_ = v___y_4488_;
v___y_4473_ = v___y_4489_;
v___y_4474_ = v___y_4490_;
v___y_4475_ = v___x_4491_;
goto v___jp_4470_;
}
}
}

LEAN_EXPORT uint64_t orb_node_disk_admission_step(uint64_t v_freeBytes_4546_, uint64_t v_reservedBytes_4547_, uint64_t v_nodeFloorBytes_4548_, uint64_t v_coreFloorBytes_4549_, uint64_t v_hysteresisBytes_4550_, uint8_t v_nodePinnedPressure_4551_){
_start:
{
uint32_t v___y_4553_; uint32_t v___y_4554_; uint8_t v___y_4561_; uint8_t v___y_4562_; uint8_t v___y_4563_; uint32_t v___y_4564_; uint8_t v___y_4570_; uint8_t v___y_4571_; uint64_t v___y_4572_; uint8_t v___y_4573_; uint8_t v___y_4581_; uint8_t v___y_4582_; uint8_t v___y_4583_; uint64_t v___y_4586_; uint64_t v___y_4587_; uint64_t v___y_4597_; uint8_t v___x_4601_;
v___x_4601_ = lean_uint64_dec_le(v_coreFloorBytes_4549_, v_nodeFloorBytes_4548_);
if (v___x_4601_ == 0)
{
v___y_4597_ = v_coreFloorBytes_4549_;
goto v___jp_4596_;
}
else
{
v___y_4597_ = v_nodeFloorBytes_4548_;
goto v___jp_4596_;
}
v___jp_4552_:
{
uint64_t v___x_4555_; uint64_t v___x_4556_; uint64_t v___x_4557_; uint64_t v___x_4558_; uint64_t v___x_4559_;
v___x_4555_ = lean_uint32_to_uint64(v___y_4554_);
v___x_4556_ = lean_uint32_to_uint64(v___y_4553_);
v___x_4557_ = 32ULL;
v___x_4558_ = lean_uint64_shift_left(v___x_4556_, v___x_4557_);
v___x_4559_ = lean_uint64_lor(v___x_4555_, v___x_4558_);
return v___x_4559_;
}
v___jp_4560_:
{
if (v___y_4562_ == 0)
{
if (v___y_4561_ == 0)
{
uint32_t v___x_4565_;
v___x_4565_ = 0;
v___y_4553_ = v___y_4564_;
v___y_4554_ = v___x_4565_;
goto v___jp_4552_;
}
else
{
if (v___y_4563_ == 0)
{
uint32_t v___x_4566_;
v___x_4566_ = 257;
v___y_4553_ = v___y_4564_;
v___y_4554_ = v___x_4566_;
goto v___jp_4552_;
}
else
{
uint32_t v___x_4567_;
v___x_4567_ = 769;
v___y_4553_ = v___y_4564_;
v___y_4554_ = v___x_4567_;
goto v___jp_4552_;
}
}
}
else
{
uint32_t v___x_4568_;
v___x_4568_ = 2;
v___y_4553_ = v___y_4564_;
v___y_4554_ = v___x_4568_;
goto v___jp_4552_;
}
}
v___jp_4569_:
{
uint64_t v___x_4574_; uint64_t v_rawHeadroomGiB_4575_; uint64_t v___x_4576_; uint8_t v___x_4577_;
v___x_4574_ = 30ULL;
v_rawHeadroomGiB_4575_ = lean_uint64_shift_right(v___y_4572_, v___x_4574_);
v___x_4576_ = 4294967295ULL;
v___x_4577_ = lean_uint64_dec_lt(v___x_4576_, v_rawHeadroomGiB_4575_);
if (v___x_4577_ == 0)
{
uint32_t v___x_4578_;
v___x_4578_ = lean_uint64_to_uint32(v_rawHeadroomGiB_4575_);
v___y_4561_ = v___y_4570_;
v___y_4562_ = v___y_4571_;
v___y_4563_ = v___y_4573_;
v___y_4564_ = v___x_4578_;
goto v___jp_4560_;
}
else
{
uint32_t v___x_4579_;
v___x_4579_ = 4294967295;
v___y_4561_ = v___y_4570_;
v___y_4562_ = v___y_4571_;
v___y_4563_ = v___y_4573_;
v___y_4564_ = v___x_4579_;
goto v___jp_4560_;
}
}
v___jp_4580_:
{
uint64_t v___x_4584_;
v___x_4584_ = 0ULL;
v___y_4570_ = v___y_4581_;
v___y_4571_ = v___y_4582_;
v___y_4572_ = v___x_4584_;
v___y_4573_ = v___y_4583_;
goto v___jp_4569_;
}
v___jp_4585_:
{
uint8_t v___x_4588_; uint8_t v___x_4589_;
v___x_4588_ = 0;
v___x_4589_ = lean_uint8_dec_eq(v_nodePinnedPressure_4551_, v___x_4588_);
if (v___x_4589_ == 0)
{
uint8_t v___x_4590_; uint8_t v_aboveFloor_4591_;
v___x_4590_ = 1;
v_aboveFloor_4591_ = lean_uint64_dec_le(v___y_4586_, v___y_4587_);
v___y_4581_ = v_aboveFloor_4591_;
v___y_4582_ = v___x_4590_;
v___y_4583_ = v___x_4589_;
goto v___jp_4580_;
}
else
{
uint8_t v___x_4592_; uint8_t v_aboveFloor_4593_;
v___x_4592_ = 0;
v_aboveFloor_4593_ = lean_uint64_dec_le(v___y_4586_, v___y_4587_);
if (v_aboveFloor_4593_ == 0)
{
v___y_4581_ = v_aboveFloor_4593_;
v___y_4582_ = v___x_4592_;
v___y_4583_ = v_aboveFloor_4593_;
goto v___jp_4580_;
}
else
{
uint64_t v___x_4594_; uint8_t v___x_4595_;
v___x_4594_ = lean_uint64_sub(v___y_4587_, v___y_4586_);
v___x_4595_ = lean_uint64_dec_lt(v___x_4594_, v_hysteresisBytes_4550_);
v___y_4570_ = v_aboveFloor_4593_;
v___y_4571_ = v___x_4592_;
v___y_4572_ = v___x_4594_;
v___y_4573_ = v___x_4595_;
goto v___jp_4569_;
}
}
}
v___jp_4596_:
{
uint8_t v___x_4598_;
v___x_4598_ = lean_uint64_dec_le(v_reservedBytes_4547_, v_freeBytes_4546_);
if (v___x_4598_ == 0)
{
uint64_t v___x_4599_;
v___x_4599_ = 0ULL;
v___y_4586_ = v___y_4597_;
v___y_4587_ = v___x_4599_;
goto v___jp_4585_;
}
else
{
uint64_t v___x_4600_;
v___x_4600_ = lean_uint64_sub(v_freeBytes_4546_, v_reservedBytes_4547_);
v___y_4586_ = v___y_4597_;
v___y_4587_ = v___x_4600_;
goto v___jp_4585_;
}
}
}
}

LEAN_EXPORT uint32_t orb_vm_lifecycle_step(uint8_t v_ownerClass_4616_, uint8_t v_busy_4617_, uint8_t v_ttlExpired_4618_, uint8_t v_graceOrIdleElapsed_4619_, uint8_t v_workingIdleEnabled_4620_, uint8_t v_supportsFreeStop_4621_, uint8_t v_minDeletePending_4622_){
_start:
{
uint8_t v___x_4623_; uint8_t v___x_4624_;
v___x_4623_ = 1;
v___x_4624_ = lean_uint8_dec_eq(v_ttlExpired_4618_, v___x_4623_);
if (v___x_4624_ == 0)
{
uint8_t v___x_4625_;
v___x_4625_ = lean_uint8_dec_eq(v_busy_4617_, v___x_4623_);
if (v___x_4625_ == 0)
{
uint8_t v___x_4626_; uint8_t v___x_4627_;
v___x_4626_ = 0;
v___x_4627_ = lean_uint8_dec_eq(v_ownerClass_4616_, v___x_4626_);
if (v___x_4627_ == 0)
{
uint8_t v___x_4628_;
v___x_4628_ = lean_uint8_dec_eq(v_ownerClass_4616_, v___x_4623_);
if (v___x_4628_ == 0)
{
uint8_t v___x_4629_; uint8_t v___x_4630_;
v___x_4629_ = 2;
v___x_4630_ = lean_uint8_dec_eq(v_ownerClass_4616_, v___x_4629_);
if (v___x_4630_ == 0)
{
uint8_t v___x_4631_;
v___x_4631_ = lean_uint8_dec_eq(v_graceOrIdleElapsed_4619_, v___x_4626_);
if (v___x_4631_ == 0)
{
uint8_t v___x_4632_;
v___x_4632_ = lean_uint8_dec_eq(v_minDeletePending_4622_, v___x_4623_);
if (v___x_4632_ == 0)
{
uint32_t v___x_4633_;
v___x_4633_ = 259;
return v___x_4633_;
}
else
{
uint32_t v___x_4634_;
v___x_4634_ = 65537;
return v___x_4634_;
}
}
else
{
uint32_t v___x_4635_;
v___x_4635_ = 1;
return v___x_4635_;
}
}
else
{
uint8_t v___x_4636_;
v___x_4636_ = lean_uint8_dec_eq(v_graceOrIdleElapsed_4619_, v___x_4626_);
if (v___x_4636_ == 0)
{
uint8_t v___x_4637_;
v___x_4637_ = lean_uint8_dec_eq(v_supportsFreeStop_4621_, v___x_4623_);
if (v___x_4637_ == 0)
{
uint8_t v___x_4638_;
v___x_4638_ = lean_uint8_dec_eq(v_minDeletePending_4622_, v___x_4623_);
if (v___x_4638_ == 0)
{
uint32_t v___x_4639_;
v___x_4639_ = 259;
return v___x_4639_;
}
else
{
uint32_t v___x_4640_;
v___x_4640_ = 65537;
return v___x_4640_;
}
}
else
{
uint32_t v___x_4641_;
v___x_4641_ = 258;
return v___x_4641_;
}
}
else
{
uint32_t v___x_4642_;
v___x_4642_ = 1;
return v___x_4642_;
}
}
}
else
{
uint8_t v___x_4643_;
v___x_4643_ = lean_uint8_dec_eq(v_workingIdleEnabled_4620_, v___x_4626_);
if (v___x_4643_ == 0)
{
uint8_t v___x_4644_;
v___x_4644_ = lean_uint8_dec_eq(v_graceOrIdleElapsed_4619_, v___x_4626_);
if (v___x_4644_ == 0)
{
uint8_t v___x_4645_;
v___x_4645_ = lean_uint8_dec_eq(v_minDeletePending_4622_, v___x_4623_);
if (v___x_4645_ == 0)
{
uint32_t v___x_4646_;
v___x_4646_ = 259;
return v___x_4646_;
}
else
{
uint32_t v___x_4647_;
v___x_4647_ = 65537;
return v___x_4647_;
}
}
else
{
uint32_t v___x_4648_;
v___x_4648_ = 1;
return v___x_4648_;
}
}
else
{
uint32_t v___x_4649_;
v___x_4649_ = 0;
return v___x_4649_;
}
}
}
else
{
uint32_t v___x_4650_;
v___x_4650_ = 0;
return v___x_4650_;
}
}
else
{
uint32_t v___x_4651_;
v___x_4651_ = 0;
return v___x_4651_;
}
}
else
{
uint8_t v___x_4652_;
v___x_4652_ = lean_uint8_dec_eq(v_minDeletePending_4622_, v___x_4623_);
if (v___x_4652_ == 0)
{
uint32_t v___x_4653_;
v___x_4653_ = 259;
return v___x_4653_;
}
else
{
uint32_t v___x_4654_;
v___x_4654_ = 65537;
return v___x_4654_;
}
}
}
}

LEAN_EXPORT uint32_t orb_vm_claim_step(uint8_t v_isLive_4671_, uint8_t v_sameTenant_4672_, uint8_t v_ownerNone_4673_, uint8_t v_ownerInLineage_4674_){
_start:
{
uint8_t v___x_4675_; uint8_t v___x_4676_;
v___x_4675_ = 1;
v___x_4676_ = lean_uint8_dec_eq(v_isLive_4671_, v___x_4675_);
if (v___x_4676_ == 0)
{
uint32_t v___x_4677_;
v___x_4677_ = 512;
return v___x_4677_;
}
else
{
uint8_t v___x_4678_;
v___x_4678_ = lean_uint8_dec_eq(v_sameTenant_4672_, v___x_4675_);
if (v___x_4678_ == 0)
{
uint32_t v___x_4679_;
v___x_4679_ = 512;
return v___x_4679_;
}
else
{
uint8_t v___x_4680_;
v___x_4680_ = lean_uint8_dec_eq(v_ownerNone_4673_, v___x_4675_);
if (v___x_4680_ == 0)
{
uint8_t v___x_4681_;
v___x_4681_ = lean_uint8_dec_eq(v_ownerInLineage_4674_, v___x_4675_);
if (v___x_4681_ == 0)
{
uint32_t v___x_4682_;
v___x_4682_ = 512;
return v___x_4682_;
}
else
{
uint32_t v___x_4683_;
v___x_4683_ = 257;
return v___x_4683_;
}
}
else
{
uint32_t v___x_4684_;
v___x_4684_ = 257;
return v___x_4684_;
}
}
}
}
}

LEAN_EXPORT uint32_t orb_compute_secret_gate(uint8_t v_isCoreReservedComputeKey_4695_, uint8_t v_callerOnManagedNode_4696_, uint8_t v_isAllowlistedManagedSecret_4697_, uint8_t v_operatorBreakGlass_4698_){
_start:
{
uint8_t v___x_4699_; uint8_t v___x_4707_;
v___x_4699_ = 1;
v___x_4707_ = lean_uint8_dec_eq(v_isCoreReservedComputeKey_4695_, v___x_4699_);
if (v___x_4707_ == 0)
{
goto v___jp_4700_;
}
else
{
uint8_t v___x_4708_; uint8_t v___x_4709_;
v___x_4708_ = 0;
v___x_4709_ = lean_uint8_dec_eq(v_operatorBreakGlass_4698_, v___x_4708_);
if (v___x_4709_ == 0)
{
goto v___jp_4700_;
}
else
{
uint32_t v___x_4710_;
v___x_4710_ = 512;
return v___x_4710_;
}
}
v___jp_4700_:
{
uint8_t v___x_4701_;
v___x_4701_ = lean_uint8_dec_eq(v_callerOnManagedNode_4696_, v___x_4699_);
if (v___x_4701_ == 0)
{
uint32_t v___x_4702_;
v___x_4702_ = 257;
return v___x_4702_;
}
else
{
uint8_t v___x_4703_; uint8_t v___x_4704_;
v___x_4703_ = 0;
v___x_4704_ = lean_uint8_dec_eq(v_isAllowlistedManagedSecret_4697_, v___x_4703_);
if (v___x_4704_ == 0)
{
uint32_t v___x_4705_;
v___x_4705_ = 257;
return v___x_4705_;
}
else
{
uint32_t v___x_4706_;
v___x_4706_ = 512;
return v___x_4706_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_wire_apply_patch_step(uint64_t v_currentRev_4721_, uint64_t v_incomingRev_4722_, uint8_t v_currentHasVal_4723_, uint32_t v_currentVal_4724_, uint8_t v_presence_4725_, uint32_t v_incomingVal_4726_){
_start:
{
uint32_t v___y_4728_; uint32_t v___y_4729_; uint8_t v___x_4735_; uint32_t v___y_4737_; uint32_t v___y_4738_; uint32_t v___y_4744_; uint32_t v___y_4745_; uint8_t v___x_4759_; uint32_t v___y_4761_;
v___x_4735_ = 1;
v___x_4759_ = lean_uint8_dec_eq(v_currentHasVal_4723_, v___x_4735_);
if (v___x_4759_ == 0)
{
uint32_t v___x_4763_;
v___x_4763_ = 0;
v___y_4761_ = v___x_4763_;
goto v___jp_4760_;
}
else
{
uint32_t v___x_4764_;
v___x_4764_ = 512;
v___y_4761_ = v___x_4764_;
goto v___jp_4760_;
}
v___jp_4727_:
{
uint64_t v___x_4730_; uint64_t v___x_4731_; uint64_t v___x_4732_; uint64_t v___x_4733_; uint64_t v___x_4734_;
v___x_4730_ = lean_uint32_to_uint64(v___y_4728_);
v___x_4731_ = lean_uint32_to_uint64(v___y_4729_);
v___x_4732_ = 32ULL;
v___x_4733_ = lean_uint64_shift_left(v___x_4731_, v___x_4732_);
v___x_4734_ = lean_uint64_lor(v___x_4730_, v___x_4733_);
return v___x_4734_;
}
v___jp_4736_:
{
uint8_t v___x_4739_; uint8_t v___x_4740_;
v___x_4739_ = 0;
v___x_4740_ = lean_uint8_dec_eq(v_presence_4725_, v___x_4739_);
if (v___x_4740_ == 0)
{
uint8_t v___x_4741_;
v___x_4741_ = lean_uint8_dec_eq(v_presence_4725_, v___x_4735_);
if (v___x_4741_ == 0)
{
uint32_t v___x_4742_;
v___x_4742_ = 0;
v___y_4728_ = v___y_4738_;
v___y_4729_ = v___x_4742_;
goto v___jp_4727_;
}
else
{
v___y_4728_ = v___y_4738_;
v___y_4729_ = v_incomingVal_4726_;
goto v___jp_4727_;
}
}
else
{
v___y_4728_ = v___y_4738_;
v___y_4729_ = v___y_4737_;
goto v___jp_4727_;
}
}
v___jp_4743_:
{
uint8_t v___x_4746_; uint8_t v_validPresence_4747_;
v___x_4746_ = 2;
v_validPresence_4747_ = lean_uint8_dec_le(v_presence_4725_, v___x_4746_);
if (v_validPresence_4747_ == 0)
{
uint32_t v___x_4748_;
v___x_4748_ = 0;
v___y_4728_ = v___x_4748_;
v___y_4729_ = v___y_4745_;
goto v___jp_4727_;
}
else
{
uint8_t v_freshRev_4749_;
v_freshRev_4749_ = lean_uint64_dec_lt(v_currentRev_4721_, v_incomingRev_4722_);
if (v_freshRev_4749_ == 0)
{
uint32_t v___x_4750_; uint32_t v___x_4751_;
v___x_4750_ = 2;
v___x_4751_ = lean_uint32_lor(v___x_4750_, v___y_4744_);
v___y_4728_ = v___x_4751_;
v___y_4729_ = v___y_4745_;
goto v___jp_4727_;
}
else
{
uint8_t v___x_4752_; uint8_t v___x_4753_;
v___x_4752_ = 0;
v___x_4753_ = lean_uint8_dec_eq(v_presence_4725_, v___x_4752_);
if (v___x_4753_ == 0)
{
uint8_t v___x_4754_;
v___x_4754_ = lean_uint8_dec_eq(v_presence_4725_, v___x_4735_);
if (v___x_4754_ == 0)
{
uint32_t v___x_4755_;
v___x_4755_ = 260;
v___y_4737_ = v___y_4745_;
v___y_4738_ = v___x_4755_;
goto v___jp_4736_;
}
else
{
uint32_t v___x_4756_;
v___x_4756_ = 769;
v___y_4737_ = v___y_4745_;
v___y_4738_ = v___x_4756_;
goto v___jp_4736_;
}
}
else
{
uint32_t v___x_4757_; uint32_t v___x_4758_;
v___x_4757_ = 259;
v___x_4758_ = lean_uint32_lor(v___x_4757_, v___y_4744_);
v___y_4737_ = v___y_4745_;
v___y_4738_ = v___x_4758_;
goto v___jp_4736_;
}
}
}
}
v___jp_4760_:
{
if (v___x_4759_ == 0)
{
uint32_t v___x_4762_;
v___x_4762_ = 0;
v___y_4744_ = v___y_4761_;
v___y_4745_ = v___x_4762_;
goto v___jp_4743_;
}
else
{
v___y_4744_ = v___y_4761_;
v___y_4745_ = v_currentVal_4724_;
goto v___jp_4743_;
}
}
}
}

LEAN_EXPORT uint64_t orb_wire_machine_step(uint32_t v_schemaId_4779_, uint64_t v_stateRev_4780_, uint64_t v_eventSeq_4781_, uint8_t v_effectKind_4782_, uint8_t v_effectAdmitted_4783_, uint32_t v_outCap_4784_, uint32_t v_requiredOutBytes_4785_){
_start:
{
uint32_t v___y_4787_; uint32_t v___y_4788_; uint32_t v_curRev32_4794_; uint8_t v_capOk_4795_; uint8_t v___y_4797_; uint8_t v___y_4798_; uint8_t v___y_4799_; uint32_t v___y_4800_; uint8_t v___y_4803_; uint8_t v___y_4804_; uint8_t v___y_4805_; uint32_t v___y_4806_; uint8_t v___y_4814_; uint8_t v___y_4815_; uint8_t v___y_4816_; uint8_t v___y_4822_; uint32_t v___x_4828_; uint8_t v___x_4829_;
v_curRev32_4794_ = lean_uint64_to_uint32(v_stateRev_4780_);
v_capOk_4795_ = lean_uint32_dec_le(v_requiredOutBytes_4785_, v_outCap_4784_);
v___x_4828_ = 1;
v___x_4829_ = lean_uint32_dec_le(v___x_4828_, v_schemaId_4779_);
if (v___x_4829_ == 0)
{
v___y_4822_ = v___x_4829_;
goto v___jp_4821_;
}
else
{
uint32_t v___x_4830_; uint8_t v___x_4831_;
v___x_4830_ = 2;
v___x_4831_ = lean_uint32_dec_le(v_schemaId_4779_, v___x_4830_);
v___y_4822_ = v___x_4831_;
goto v___jp_4821_;
}
v___jp_4786_:
{
uint64_t v___x_4789_; uint64_t v___x_4790_; uint64_t v___x_4791_; uint64_t v___x_4792_; uint64_t v___x_4793_;
v___x_4789_ = lean_uint32_to_uint64(v___y_4787_);
v___x_4790_ = lean_uint32_to_uint64(v___y_4788_);
v___x_4791_ = 32ULL;
v___x_4792_ = lean_uint64_shift_left(v___x_4790_, v___x_4791_);
v___x_4793_ = lean_uint64_lor(v___x_4789_, v___x_4792_);
return v___x_4793_;
}
v___jp_4796_:
{
if (v_capOk_4795_ == 0)
{
v___y_4787_ = v___y_4800_;
v___y_4788_ = v_curRev32_4794_;
goto v___jp_4786_;
}
else
{
if (v___y_4797_ == 0)
{
v___y_4787_ = v___y_4800_;
v___y_4788_ = v_curRev32_4794_;
goto v___jp_4786_;
}
else
{
if (v___y_4798_ == 0)
{
v___y_4787_ = v___y_4800_;
v___y_4788_ = v_curRev32_4794_;
goto v___jp_4786_;
}
else
{
if (v___y_4799_ == 0)
{
v___y_4787_ = v___y_4800_;
v___y_4788_ = v_curRev32_4794_;
goto v___jp_4786_;
}
else
{
uint32_t v___x_4801_;
v___x_4801_ = lean_uint64_to_uint32(v_eventSeq_4781_);
v___y_4787_ = v___y_4800_;
v___y_4788_ = v___x_4801_;
goto v___jp_4786_;
}
}
}
}
}
v___jp_4802_:
{
if (v_capOk_4795_ == 0)
{
uint32_t v___x_4807_;
v___x_4807_ = 5;
v___y_4797_ = v___y_4803_;
v___y_4798_ = v___y_4804_;
v___y_4799_ = v___y_4805_;
v___y_4800_ = v___x_4807_;
goto v___jp_4796_;
}
else
{
if (v___y_4803_ == 0)
{
uint32_t v___x_4808_;
v___x_4808_ = 2;
v___y_4797_ = v___y_4803_;
v___y_4798_ = v___y_4804_;
v___y_4799_ = v___y_4805_;
v___y_4800_ = v___x_4808_;
goto v___jp_4796_;
}
else
{
if (v___y_4804_ == 0)
{
uint32_t v___x_4809_;
v___x_4809_ = 3;
v___y_4797_ = v___y_4803_;
v___y_4798_ = v___y_4804_;
v___y_4799_ = v___y_4805_;
v___y_4800_ = v___x_4809_;
goto v___jp_4796_;
}
else
{
if (v___y_4805_ == 0)
{
uint32_t v___x_4810_;
v___x_4810_ = 4;
v___y_4797_ = v___y_4803_;
v___y_4798_ = v___y_4804_;
v___y_4799_ = v___y_4805_;
v___y_4800_ = v___x_4810_;
goto v___jp_4796_;
}
else
{
uint32_t v___x_4811_; uint32_t v___x_4812_;
v___x_4811_ = 257;
v___x_4812_ = lean_uint32_lor(v___x_4811_, v___y_4806_);
v___y_4797_ = v___y_4803_;
v___y_4798_ = v___y_4804_;
v___y_4799_ = v___y_4805_;
v___y_4800_ = v___x_4812_;
goto v___jp_4796_;
}
}
}
}
}
v___jp_4813_:
{
uint8_t v___x_4817_; uint8_t v___x_4818_;
v___x_4817_ = 0;
v___x_4818_ = lean_uint8_dec_eq(v_effectKind_4782_, v___x_4817_);
if (v___x_4818_ == 0)
{
uint32_t v___x_4819_;
v___x_4819_ = 512;
v___y_4803_ = v___y_4814_;
v___y_4804_ = v___y_4815_;
v___y_4805_ = v___y_4816_;
v___y_4806_ = v___x_4819_;
goto v___jp_4802_;
}
else
{
uint32_t v___x_4820_;
v___x_4820_ = 0;
v___y_4803_ = v___y_4814_;
v___y_4804_ = v___y_4815_;
v___y_4805_ = v___y_4816_;
v___y_4806_ = v___x_4820_;
goto v___jp_4802_;
}
}
v___jp_4821_:
{
uint8_t v_seqFresh_4823_; uint8_t v___x_4824_; uint8_t v___x_4825_;
v_seqFresh_4823_ = lean_uint64_dec_lt(v_stateRev_4780_, v_eventSeq_4781_);
v___x_4824_ = 1;
v___x_4825_ = lean_uint8_dec_eq(v_effectAdmitted_4783_, v___x_4824_);
if (v___x_4825_ == 0)
{
v___y_4814_ = v___y_4822_;
v___y_4815_ = v_seqFresh_4823_;
v___y_4816_ = v___x_4825_;
goto v___jp_4813_;
}
else
{
uint8_t v___x_4826_; uint8_t v___x_4827_;
v___x_4826_ = 5;
v___x_4827_ = lean_uint8_dec_le(v_effectKind_4782_, v___x_4826_);
v___y_4814_ = v___y_4822_;
v___y_4815_ = v_seqFresh_4823_;
v___y_4816_ = v___x_4827_;
goto v___jp_4813_;
}
}
}
}

LEAN_EXPORT uint64_t orb_hierarchy_merge_step(uint64_t v_currentEpoch_4848_, uint64_t v_incomingEpoch_4849_, uint64_t v_archiveEpoch_4850_, uint8_t v_curArchived_4851_, uint8_t v_curSuperseded_4852_, uint8_t v_isPartialPatch_4853_, uint8_t v_parentPresence_4854_, uint32_t v_curParentOrd_4855_, uint32_t v_incParentOrd_4856_, uint8_t v_incArchive_4857_, uint8_t v_incUnarchive_4858_, uint8_t v_incSupersede_4859_){
_start:
{
uint32_t v___y_4861_; uint32_t v___y_4862_; uint32_t v___y_4863_; uint32_t v___y_4864_; uint32_t v___y_4865_; uint32_t v___y_4875_; uint32_t v___y_4876_; uint32_t v___y_4877_; uint32_t v___y_4878_; uint32_t v___y_4881_; uint32_t v___y_4882_; uint32_t v___y_4883_; uint32_t v___y_4886_; uint8_t v___y_4887_; uint8_t v___y_4888_; uint8_t v___y_4889_; uint32_t v___y_4890_; uint32_t v___y_4891_; uint32_t v___y_4896_; uint8_t v___y_4897_; uint8_t v___y_4898_; uint8_t v___y_4899_; uint8_t v___y_4900_; uint32_t v___y_4901_; uint8_t v___y_4905_; uint8_t v___y_4906_; uint8_t v___y_4907_; uint8_t v___y_4908_; uint8_t v___y_4909_; uint32_t v___y_4910_; uint8_t v___x_4913_; uint8_t v___y_4915_; uint8_t v___y_4916_; uint8_t v___y_4917_; uint8_t v___y_4918_; uint8_t v___y_4919_; uint8_t v___y_4920_; uint8_t v___y_4921_; uint8_t v___y_4922_; uint8_t v___y_4923_; uint8_t v___y_4932_; uint8_t v___y_4933_; uint8_t v___y_4934_; uint8_t v___y_4935_; uint8_t v___y_4936_; uint8_t v___y_4937_; uint8_t v___y_4938_; uint8_t v___y_4939_; uint8_t v___y_4940_; uint8_t v___x_4942_; uint8_t v___y_4944_; uint8_t v___y_4945_; uint8_t v___y_4946_; uint8_t v___y_4947_; uint8_t v___y_4948_; uint8_t v___y_4949_; uint8_t v___y_4950_; uint8_t v___y_4951_; uint8_t v___y_4952_; uint8_t v___y_4955_; uint8_t v___y_4956_; uint8_t v___y_4957_; uint8_t v___y_4958_; uint8_t v___y_4959_; uint8_t v___y_4960_; uint8_t v___y_4961_; uint8_t v___y_4962_; uint8_t v___y_4963_; uint8_t v___y_4965_; uint8_t v___y_4966_; uint8_t v___y_4967_; uint8_t v___y_4968_; uint8_t v___y_4969_; uint8_t v___y_4970_; uint8_t v___y_4971_; uint8_t v___y_4972_; uint8_t v___y_4973_; uint8_t v___y_4977_;
v___x_4913_ = 1;
v___x_4942_ = lean_uint8_dec_eq(v_curSuperseded_4852_, v___x_4913_);
if (v___x_4942_ == 0)
{
uint8_t v___x_4988_;
v___x_4988_ = lean_uint8_dec_eq(v_incSupersede_4859_, v___x_4913_);
v___y_4977_ = v___x_4988_;
goto v___jp_4976_;
}
else
{
v___y_4977_ = v___x_4942_;
goto v___jp_4976_;
}
v___jp_4860_:
{
uint32_t v___x_4866_; uint32_t v___x_4867_; uint32_t v_lo32_4868_; uint64_t v___x_4869_; uint64_t v___x_4870_; uint64_t v___x_4871_; uint64_t v___x_4872_; uint64_t v___x_4873_;
v___x_4866_ = lean_uint32_lor(v___y_4865_, v___y_4864_);
v___x_4867_ = lean_uint32_lor(v___x_4866_, v___y_4863_);
v_lo32_4868_ = lean_uint32_lor(v___x_4867_, v___y_4862_);
v___x_4869_ = lean_uint32_to_uint64(v_lo32_4868_);
v___x_4870_ = lean_uint32_to_uint64(v___y_4861_);
v___x_4871_ = 32ULL;
v___x_4872_ = lean_uint64_shift_left(v___x_4870_, v___x_4871_);
v___x_4873_ = lean_uint64_lor(v___x_4869_, v___x_4872_);
return v___x_4873_;
}
v___jp_4874_:
{
uint32_t v___x_4879_;
v___x_4879_ = 257;
v___y_4861_ = v___y_4875_;
v___y_4862_ = v___y_4878_;
v___y_4863_ = v___y_4877_;
v___y_4864_ = v___y_4876_;
v___y_4865_ = v___x_4879_;
goto v___jp_4860_;
}
v___jp_4880_:
{
uint32_t v___x_4884_;
v___x_4884_ = 0;
v___y_4875_ = v___y_4881_;
v___y_4876_ = v___y_4883_;
v___y_4877_ = v___y_4882_;
v___y_4878_ = v___x_4884_;
goto v___jp_4874_;
}
v___jp_4885_:
{
if (v___y_4888_ == 0)
{
uint32_t v___x_4892_; uint32_t v___x_4893_;
v___x_4892_ = 0;
v___x_4893_ = 2;
v___y_4861_ = v___y_4886_;
v___y_4862_ = v___x_4892_;
v___y_4863_ = v___y_4891_;
v___y_4864_ = v___y_4890_;
v___y_4865_ = v___x_4893_;
goto v___jp_4860_;
}
else
{
if (v___y_4889_ == 0)
{
v___y_4881_ = v___y_4886_;
v___y_4882_ = v___y_4891_;
v___y_4883_ = v___y_4890_;
goto v___jp_4880_;
}
else
{
if (v___y_4887_ == 0)
{
v___y_4881_ = v___y_4886_;
v___y_4882_ = v___y_4891_;
v___y_4883_ = v___y_4890_;
goto v___jp_4880_;
}
else
{
uint32_t v___x_4894_;
v___x_4894_ = 2048;
v___y_4875_ = v___y_4886_;
v___y_4876_ = v___y_4890_;
v___y_4877_ = v___y_4891_;
v___y_4878_ = v___x_4894_;
goto v___jp_4874_;
}
}
}
}
v___jp_4895_:
{
if (v___y_4897_ == 0)
{
uint32_t v___x_4902_;
v___x_4902_ = 0;
v___y_4886_ = v___y_4896_;
v___y_4887_ = v___y_4898_;
v___y_4888_ = v___y_4899_;
v___y_4889_ = v___y_4900_;
v___y_4890_ = v___y_4901_;
v___y_4891_ = v___x_4902_;
goto v___jp_4885_;
}
else
{
uint32_t v___x_4903_;
v___x_4903_ = 1024;
v___y_4886_ = v___y_4896_;
v___y_4887_ = v___y_4898_;
v___y_4888_ = v___y_4899_;
v___y_4889_ = v___y_4900_;
v___y_4890_ = v___y_4901_;
v___y_4891_ = v___x_4903_;
goto v___jp_4885_;
}
}
v___jp_4904_:
{
if (v___y_4909_ == 0)
{
uint32_t v___x_4911_;
v___x_4911_ = 0;
v___y_4896_ = v___y_4910_;
v___y_4897_ = v___y_4906_;
v___y_4898_ = v___y_4905_;
v___y_4899_ = v___y_4907_;
v___y_4900_ = v___y_4908_;
v___y_4901_ = v___x_4911_;
goto v___jp_4895_;
}
else
{
uint32_t v___x_4912_;
v___x_4912_ = 512;
v___y_4896_ = v___y_4910_;
v___y_4897_ = v___y_4906_;
v___y_4898_ = v___y_4905_;
v___y_4899_ = v___y_4907_;
v___y_4900_ = v___y_4908_;
v___y_4901_ = v___x_4912_;
goto v___jp_4895_;
}
}
v___jp_4914_:
{
if (v___y_4919_ == 0)
{
v___y_4905_ = v___y_4917_;
v___y_4906_ = v___y_4918_;
v___y_4907_ = v___y_4919_;
v___y_4908_ = v___y_4920_;
v___y_4909_ = v___y_4921_;
v___y_4910_ = v_curParentOrd_4855_;
goto v___jp_4904_;
}
else
{
if (v___y_4915_ == 0)
{
v___y_4905_ = v___y_4917_;
v___y_4906_ = v___y_4918_;
v___y_4907_ = v___y_4915_;
v___y_4908_ = v___y_4920_;
v___y_4909_ = v___y_4921_;
v___y_4910_ = v_curParentOrd_4855_;
goto v___jp_4904_;
}
else
{
if (v___y_4922_ == 0)
{
if (v___y_4923_ == 0)
{
if (v___y_4916_ == 0)
{
uint8_t v___x_4924_;
v___x_4924_ = lean_uint8_dec_eq(v_parentPresence_4854_, v___x_4913_);
if (v___x_4924_ == 0)
{
uint32_t v___x_4925_;
v___x_4925_ = 0;
v___y_4905_ = v___y_4917_;
v___y_4906_ = v___y_4918_;
v___y_4907_ = v___y_4915_;
v___y_4908_ = v___y_4920_;
v___y_4909_ = v___y_4921_;
v___y_4910_ = v___x_4925_;
goto v___jp_4904_;
}
else
{
v___y_4905_ = v___y_4917_;
v___y_4906_ = v___y_4918_;
v___y_4907_ = v___y_4915_;
v___y_4908_ = v___y_4920_;
v___y_4909_ = v___y_4921_;
v___y_4910_ = v_incParentOrd_4856_;
goto v___jp_4904_;
}
}
else
{
uint8_t v___x_4926_; uint8_t v___x_4927_;
v___x_4926_ = 0;
v___x_4927_ = lean_uint8_dec_eq(v_parentPresence_4854_, v___x_4926_);
if (v___x_4927_ == 0)
{
uint8_t v___x_4928_;
v___x_4928_ = lean_uint8_dec_eq(v_parentPresence_4854_, v___x_4913_);
if (v___x_4928_ == 0)
{
uint32_t v___x_4929_;
v___x_4929_ = 0;
v___y_4905_ = v___y_4917_;
v___y_4906_ = v___y_4918_;
v___y_4907_ = v___y_4915_;
v___y_4908_ = v___y_4920_;
v___y_4909_ = v___y_4921_;
v___y_4910_ = v___x_4929_;
goto v___jp_4904_;
}
else
{
v___y_4905_ = v___y_4917_;
v___y_4906_ = v___y_4918_;
v___y_4907_ = v___y_4915_;
v___y_4908_ = v___y_4920_;
v___y_4909_ = v___y_4921_;
v___y_4910_ = v_incParentOrd_4856_;
goto v___jp_4904_;
}
}
else
{
v___y_4905_ = v___y_4917_;
v___y_4906_ = v___y_4918_;
v___y_4907_ = v___y_4915_;
v___y_4908_ = v___y_4920_;
v___y_4909_ = v___y_4921_;
v___y_4910_ = v_curParentOrd_4855_;
goto v___jp_4904_;
}
}
}
else
{
v___y_4905_ = v___y_4917_;
v___y_4906_ = v___y_4918_;
v___y_4907_ = v___y_4922_;
v___y_4908_ = v___y_4920_;
v___y_4909_ = v___y_4921_;
v___y_4910_ = v_curParentOrd_4855_;
goto v___jp_4904_;
}
}
else
{
uint8_t v___x_4930_;
v___x_4930_ = 0;
v___y_4905_ = v___y_4917_;
v___y_4906_ = v___y_4918_;
v___y_4907_ = v___x_4930_;
v___y_4908_ = v___y_4920_;
v___y_4909_ = v___y_4921_;
v___y_4910_ = v_curParentOrd_4855_;
goto v___jp_4904_;
}
}
}
}
v___jp_4931_:
{
if (v___y_4936_ == 0)
{
v___y_4915_ = v___y_4932_;
v___y_4916_ = v___y_4933_;
v___y_4917_ = v___y_4936_;
v___y_4918_ = v___y_4935_;
v___y_4919_ = v___y_4937_;
v___y_4920_ = v___y_4938_;
v___y_4921_ = v___y_4939_;
v___y_4922_ = v___y_4940_;
v___y_4923_ = v___y_4936_;
goto v___jp_4914_;
}
else
{
if (v___y_4935_ == 0)
{
if (v___y_4934_ == 0)
{
if (v___y_4938_ == 0)
{
v___y_4915_ = v___y_4932_;
v___y_4916_ = v___y_4933_;
v___y_4917_ = v___y_4936_;
v___y_4918_ = v___y_4935_;
v___y_4919_ = v___y_4937_;
v___y_4920_ = v___y_4938_;
v___y_4921_ = v___y_4939_;
v___y_4922_ = v___y_4940_;
v___y_4923_ = v___y_4936_;
goto v___jp_4914_;
}
else
{
v___y_4915_ = v___y_4932_;
v___y_4916_ = v___y_4933_;
v___y_4917_ = v___y_4936_;
v___y_4918_ = v___y_4935_;
v___y_4919_ = v___y_4937_;
v___y_4920_ = v___y_4938_;
v___y_4921_ = v___y_4939_;
v___y_4922_ = v___y_4940_;
v___y_4923_ = v___y_4934_;
goto v___jp_4914_;
}
}
else
{
v___y_4915_ = v___y_4932_;
v___y_4916_ = v___y_4933_;
v___y_4917_ = v___y_4936_;
v___y_4918_ = v___y_4935_;
v___y_4919_ = v___y_4937_;
v___y_4920_ = v___y_4938_;
v___y_4921_ = v___y_4939_;
v___y_4922_ = v___y_4940_;
v___y_4923_ = v___y_4935_;
goto v___jp_4914_;
}
}
else
{
uint8_t v___x_4941_;
v___x_4941_ = 0;
v___y_4915_ = v___y_4932_;
v___y_4916_ = v___y_4933_;
v___y_4917_ = v___y_4936_;
v___y_4918_ = v___y_4935_;
v___y_4919_ = v___y_4937_;
v___y_4920_ = v___y_4938_;
v___y_4921_ = v___y_4939_;
v___y_4922_ = v___y_4940_;
v___y_4923_ = v___x_4941_;
goto v___jp_4914_;
}
}
}
v___jp_4943_:
{
if (v___x_4942_ == 0)
{
v___y_4932_ = v___y_4944_;
v___y_4933_ = v___y_4945_;
v___y_4934_ = v___y_4947_;
v___y_4935_ = v___y_4949_;
v___y_4936_ = v___y_4948_;
v___y_4937_ = v___y_4950_;
v___y_4938_ = v___y_4951_;
v___y_4939_ = v___y_4952_;
v___y_4940_ = v___x_4942_;
goto v___jp_4931_;
}
else
{
if (v___y_4946_ == 0)
{
v___y_4932_ = v___y_4944_;
v___y_4933_ = v___y_4945_;
v___y_4934_ = v___y_4947_;
v___y_4935_ = v___y_4949_;
v___y_4936_ = v___y_4948_;
v___y_4937_ = v___y_4950_;
v___y_4938_ = v___y_4951_;
v___y_4939_ = v___y_4952_;
v___y_4940_ = v___x_4942_;
goto v___jp_4931_;
}
else
{
uint8_t v___x_4953_;
v___x_4953_ = 0;
v___y_4932_ = v___y_4944_;
v___y_4933_ = v___y_4945_;
v___y_4934_ = v___y_4947_;
v___y_4935_ = v___y_4949_;
v___y_4936_ = v___y_4948_;
v___y_4937_ = v___y_4950_;
v___y_4938_ = v___y_4951_;
v___y_4939_ = v___y_4952_;
v___y_4940_ = v___x_4953_;
goto v___jp_4931_;
}
}
}
v___jp_4954_:
{
if (v___y_4962_ == 0)
{
v___y_4944_ = v___y_4955_;
v___y_4945_ = v___y_4956_;
v___y_4946_ = v___y_4957_;
v___y_4947_ = v___y_4958_;
v___y_4948_ = v___y_4961_;
v___y_4949_ = v___y_4960_;
v___y_4950_ = v___y_4962_;
v___y_4951_ = v___y_4963_;
v___y_4952_ = v___y_4961_;
goto v___jp_4943_;
}
else
{
if (v___y_4955_ == 0)
{
v___y_4944_ = v___y_4955_;
v___y_4945_ = v___y_4956_;
v___y_4946_ = v___y_4957_;
v___y_4947_ = v___y_4958_;
v___y_4948_ = v___y_4961_;
v___y_4949_ = v___y_4960_;
v___y_4950_ = v___y_4962_;
v___y_4951_ = v___y_4963_;
v___y_4952_ = v___y_4961_;
goto v___jp_4943_;
}
else
{
if (v___y_4958_ == 0)
{
if (v___y_4963_ == 0)
{
v___y_4944_ = v___y_4955_;
v___y_4945_ = v___y_4956_;
v___y_4946_ = v___y_4957_;
v___y_4947_ = v___y_4958_;
v___y_4948_ = v___y_4961_;
v___y_4949_ = v___y_4960_;
v___y_4950_ = v___y_4962_;
v___y_4951_ = v___y_4963_;
v___y_4952_ = v___y_4961_;
goto v___jp_4943_;
}
else
{
v___y_4944_ = v___y_4955_;
v___y_4945_ = v___y_4956_;
v___y_4946_ = v___y_4957_;
v___y_4947_ = v___y_4958_;
v___y_4948_ = v___y_4961_;
v___y_4949_ = v___y_4960_;
v___y_4950_ = v___y_4962_;
v___y_4951_ = v___y_4963_;
v___y_4952_ = v___y_4958_;
goto v___jp_4943_;
}
}
else
{
v___y_4944_ = v___y_4955_;
v___y_4945_ = v___y_4956_;
v___y_4946_ = v___y_4957_;
v___y_4947_ = v___y_4958_;
v___y_4948_ = v___y_4961_;
v___y_4949_ = v___y_4960_;
v___y_4950_ = v___y_4962_;
v___y_4951_ = v___y_4963_;
v___y_4952_ = v___y_4959_;
goto v___jp_4943_;
}
}
}
}
v___jp_4964_:
{
if (v___y_4970_ == 0)
{
if (v___y_4966_ == 0)
{
v___y_4955_ = v___y_4973_;
v___y_4956_ = v___y_4965_;
v___y_4957_ = v___y_4967_;
v___y_4958_ = v___y_4968_;
v___y_4959_ = v___y_4971_;
v___y_4960_ = v___y_4970_;
v___y_4961_ = v___y_4969_;
v___y_4962_ = v___y_4972_;
v___y_4963_ = v___y_4966_;
goto v___jp_4954_;
}
else
{
if (v___y_4968_ == 0)
{
uint8_t v_unarchEpochOk_4974_;
v_unarchEpochOk_4974_ = lean_uint64_dec_lt(v_archiveEpoch_4850_, v_incomingEpoch_4849_);
v___y_4955_ = v___y_4973_;
v___y_4956_ = v___y_4965_;
v___y_4957_ = v___y_4967_;
v___y_4958_ = v___y_4968_;
v___y_4959_ = v___y_4971_;
v___y_4960_ = v___y_4970_;
v___y_4961_ = v___y_4969_;
v___y_4962_ = v___y_4972_;
v___y_4963_ = v_unarchEpochOk_4974_;
goto v___jp_4954_;
}
else
{
v___y_4955_ = v___y_4973_;
v___y_4956_ = v___y_4965_;
v___y_4957_ = v___y_4967_;
v___y_4958_ = v___y_4968_;
v___y_4959_ = v___y_4971_;
v___y_4960_ = v___y_4970_;
v___y_4961_ = v___y_4969_;
v___y_4962_ = v___y_4972_;
v___y_4963_ = v___y_4970_;
goto v___jp_4954_;
}
}
}
else
{
uint8_t v___x_4975_;
v___x_4975_ = 0;
v___y_4944_ = v___y_4973_;
v___y_4945_ = v___y_4965_;
v___y_4946_ = v___y_4967_;
v___y_4947_ = v___y_4968_;
v___y_4948_ = v___y_4969_;
v___y_4949_ = v___y_4970_;
v___y_4950_ = v___y_4972_;
v___y_4951_ = v___x_4975_;
v___y_4952_ = v___y_4971_;
goto v___jp_4943_;
}
}
v___jp_4976_:
{
uint8_t v_curArchBool_4978_; uint8_t v_incArchBool_4979_; uint8_t v_incUnarchBool_4980_; uint8_t v_incSupBool_4981_; uint8_t v___x_4982_; uint8_t v_validPresence_4983_; uint8_t v___x_4984_; uint8_t v___x_4985_;
v_curArchBool_4978_ = lean_uint8_dec_eq(v_curArchived_4851_, v___x_4913_);
v_incArchBool_4979_ = lean_uint8_dec_eq(v_incArchive_4857_, v___x_4913_);
v_incUnarchBool_4980_ = lean_uint8_dec_eq(v_incUnarchive_4858_, v___x_4913_);
v_incSupBool_4981_ = lean_uint8_dec_eq(v_incSupersede_4859_, v___x_4913_);
v___x_4982_ = 2;
v_validPresence_4983_ = lean_uint8_dec_le(v_parentPresence_4854_, v___x_4982_);
v___x_4984_ = lean_uint8_dec_eq(v_isPartialPatch_4853_, v___x_4913_);
v___x_4985_ = 1;
if (v___x_4984_ == 0)
{
uint8_t v___x_4986_;
v___x_4986_ = lean_uint64_dec_le(v_currentEpoch_4848_, v_incomingEpoch_4849_);
v___y_4965_ = v___x_4984_;
v___y_4966_ = v_incUnarchBool_4980_;
v___y_4967_ = v_incSupBool_4981_;
v___y_4968_ = v_incArchBool_4979_;
v___y_4969_ = v_curArchBool_4978_;
v___y_4970_ = v___y_4977_;
v___y_4971_ = v___x_4985_;
v___y_4972_ = v_validPresence_4983_;
v___y_4973_ = v___x_4986_;
goto v___jp_4964_;
}
else
{
uint8_t v___x_4987_;
v___x_4987_ = lean_uint64_dec_lt(v_currentEpoch_4848_, v_incomingEpoch_4849_);
v___y_4965_ = v___x_4984_;
v___y_4966_ = v_incUnarchBool_4980_;
v___y_4967_ = v_incSupBool_4981_;
v___y_4968_ = v_incArchBool_4979_;
v___y_4969_ = v_curArchBool_4978_;
v___y_4970_ = v___y_4977_;
v___y_4971_ = v___x_4985_;
v___y_4972_ = v_validPresence_4983_;
v___y_4973_ = v___x_4987_;
goto v___jp_4964_;
}
}
}
}

LEAN_EXPORT uint64_t orb_transcript_fold_step(uint64_t v_lastAppliedSeq_5108_, uint64_t v_incomingSeq_5109_, uint32_t v_entryCount_5110_, uint8_t v_thinkingOpen_5111_, uint8_t v_normalizedAction_5112_, uint8_t v_isReplayFromLog_5113_){
_start:
{
uint32_t v___y_5115_; uint32_t v___y_5116_; uint32_t v___y_5123_; uint8_t v___y_5130_; uint32_t v___y_5131_; uint8_t v___x_5132_; uint8_t v___x_5133_; uint8_t v___y_5135_; uint8_t v___y_5136_; uint8_t v___y_5137_; uint8_t v___y_5138_; uint32_t v___y_5139_; uint8_t v___y_5140_; uint8_t v___x_5152_; uint8_t v___y_5154_; uint8_t v___y_5155_; uint8_t v___y_5156_; uint32_t v___y_5157_; uint8_t v___y_5158_; uint8_t v___y_5166_; uint32_t v___y_5167_; uint8_t v___y_5168_; uint32_t v___y_5182_;
v___x_5132_ = 1;
v___x_5133_ = lean_uint8_dec_eq(v_thinkingOpen_5111_, v___x_5132_);
v___x_5152_ = 1;
if (v___x_5133_ == 0)
{
uint32_t v___x_5188_;
v___x_5188_ = 0;
v___y_5182_ = v___x_5188_;
goto v___jp_5181_;
}
else
{
uint32_t v___x_5189_;
v___x_5189_ = 512;
v___y_5182_ = v___x_5189_;
goto v___jp_5181_;
}
v___jp_5114_:
{
uint64_t v___x_5117_; uint64_t v___x_5118_; uint64_t v___x_5119_; uint64_t v___x_5120_; uint64_t v___x_5121_;
v___x_5117_ = lean_uint32_to_uint64(v___y_5115_);
v___x_5118_ = lean_uint32_to_uint64(v___y_5116_);
v___x_5119_ = 32ULL;
v___x_5120_ = lean_uint64_shift_left(v___x_5118_, v___x_5119_);
v___x_5121_ = lean_uint64_lor(v___x_5117_, v___x_5120_);
return v___x_5121_;
}
v___jp_5122_:
{
uint32_t v___x_5124_; uint8_t v___x_5125_;
v___x_5124_ = 4294967294;
v___x_5125_ = lean_uint32_dec_le(v_entryCount_5110_, v___x_5124_);
if (v___x_5125_ == 0)
{
uint32_t v___x_5126_;
v___x_5126_ = 4294967295;
v___y_5115_ = v___y_5123_;
v___y_5116_ = v___x_5126_;
goto v___jp_5114_;
}
else
{
uint32_t v___x_5127_; uint32_t v___x_5128_;
v___x_5127_ = 1;
v___x_5128_ = lean_uint32_add(v_entryCount_5110_, v___x_5127_);
v___y_5115_ = v___y_5123_;
v___y_5116_ = v___x_5128_;
goto v___jp_5114_;
}
}
v___jp_5129_:
{
if (v___y_5130_ == 0)
{
v___y_5115_ = v___y_5131_;
v___y_5116_ = v_entryCount_5110_;
goto v___jp_5114_;
}
else
{
v___y_5123_ = v___y_5131_;
goto v___jp_5122_;
}
}
v___jp_5134_:
{
if (v___y_5136_ == 0)
{
if (v___y_5135_ == 0)
{
uint32_t v___x_5141_; uint32_t v___x_5142_;
v___x_5141_ = 2051;
v___x_5142_ = lean_uint32_lor(v___x_5141_, v___y_5139_);
v___y_5115_ = v___x_5142_;
v___y_5116_ = v_entryCount_5110_;
goto v___jp_5114_;
}
else
{
if (v___y_5138_ == 0)
{
if (v___y_5137_ == 0)
{
if (v___y_5140_ == 0)
{
uint32_t v___x_5143_; uint32_t v___x_5144_;
v___x_5143_ = 4;
v___x_5144_ = lean_uint32_lor(v___x_5143_, v___y_5139_);
v___y_5115_ = v___x_5144_;
v___y_5116_ = v_entryCount_5110_;
goto v___jp_5114_;
}
else
{
uint32_t v___x_5145_; uint32_t v___x_5146_;
v___x_5145_ = 260;
v___x_5146_ = lean_uint32_lor(v___x_5145_, v___y_5139_);
v___y_5115_ = v___x_5146_;
v___y_5116_ = v_entryCount_5110_;
goto v___jp_5114_;
}
}
else
{
if (v___x_5133_ == 0)
{
uint32_t v___x_5147_;
v___x_5147_ = 257;
v___y_5123_ = v___x_5147_;
goto v___jp_5122_;
}
else
{
uint32_t v___x_5148_;
v___x_5148_ = 1281;
v___y_5123_ = v___x_5148_;
goto v___jp_5122_;
}
}
}
else
{
uint32_t v___x_5149_;
v___x_5149_ = 769;
v___y_5130_ = v___y_5137_;
v___y_5131_ = v___x_5149_;
goto v___jp_5129_;
}
}
}
else
{
uint32_t v___x_5150_; uint32_t v___x_5151_;
v___x_5150_ = 2;
v___x_5151_ = lean_uint32_lor(v___x_5150_, v___y_5139_);
if (v___y_5135_ == 0)
{
v___y_5115_ = v___x_5151_;
v___y_5116_ = v_entryCount_5110_;
goto v___jp_5114_;
}
else
{
v___y_5130_ = v___y_5137_;
v___y_5131_ = v___x_5151_;
goto v___jp_5129_;
}
}
}
v___jp_5153_:
{
uint8_t v___x_5159_; uint8_t v___x_5160_;
v___x_5159_ = 2;
v___x_5160_ = lean_uint8_dec_eq(v_normalizedAction_5112_, v___x_5159_);
if (v___x_5160_ == 0)
{
uint8_t v___x_5161_; uint8_t v___x_5162_;
v___x_5161_ = 3;
v___x_5162_ = lean_uint8_dec_eq(v_normalizedAction_5112_, v___x_5161_);
if (v___x_5162_ == 0)
{
uint8_t v___x_5163_; uint8_t v___x_5164_;
v___x_5163_ = 8;
v___x_5164_ = lean_uint8_dec_eq(v_normalizedAction_5112_, v___x_5163_);
v___y_5135_ = v___y_5154_;
v___y_5136_ = v___y_5155_;
v___y_5137_ = v___y_5158_;
v___y_5138_ = v___y_5156_;
v___y_5139_ = v___y_5157_;
v___y_5140_ = v___x_5164_;
goto v___jp_5134_;
}
else
{
v___y_5135_ = v___y_5154_;
v___y_5136_ = v___y_5155_;
v___y_5137_ = v___y_5158_;
v___y_5138_ = v___y_5156_;
v___y_5139_ = v___y_5157_;
v___y_5140_ = v___x_5152_;
goto v___jp_5134_;
}
}
else
{
v___y_5135_ = v___y_5154_;
v___y_5136_ = v___y_5155_;
v___y_5137_ = v___y_5158_;
v___y_5138_ = v___y_5156_;
v___y_5139_ = v___y_5157_;
v___y_5140_ = v___x_5152_;
goto v___jp_5134_;
}
}
v___jp_5165_:
{
uint8_t v___x_5169_; uint8_t v_isOpenThink_5170_; uint8_t v___x_5171_; uint8_t v___x_5172_;
v___x_5169_ = 4;
v_isOpenThink_5170_ = lean_uint8_dec_eq(v_normalizedAction_5112_, v___x_5169_);
v___x_5171_ = 5;
v___x_5172_ = lean_uint8_dec_eq(v_normalizedAction_5112_, v___x_5171_);
if (v___x_5172_ == 0)
{
uint8_t v___x_5173_; uint8_t v___x_5174_;
v___x_5173_ = 6;
v___x_5174_ = lean_uint8_dec_eq(v_normalizedAction_5112_, v___x_5173_);
if (v___x_5174_ == 0)
{
uint8_t v___x_5175_; uint8_t v___x_5176_;
v___x_5175_ = 7;
v___x_5176_ = lean_uint8_dec_eq(v_normalizedAction_5112_, v___x_5175_);
if (v___x_5176_ == 0)
{
uint8_t v___x_5177_; uint8_t v___x_5178_;
v___x_5177_ = 9;
v___x_5178_ = lean_uint8_dec_eq(v_normalizedAction_5112_, v___x_5177_);
if (v___x_5178_ == 0)
{
uint8_t v___x_5179_; uint8_t v___x_5180_;
v___x_5179_ = 10;
v___x_5180_ = lean_uint8_dec_eq(v_normalizedAction_5112_, v___x_5179_);
v___y_5154_ = v___y_5168_;
v___y_5155_ = v___y_5166_;
v___y_5156_ = v_isOpenThink_5170_;
v___y_5157_ = v___y_5167_;
v___y_5158_ = v___x_5180_;
goto v___jp_5153_;
}
else
{
v___y_5154_ = v___y_5168_;
v___y_5155_ = v___y_5166_;
v___y_5156_ = v_isOpenThink_5170_;
v___y_5157_ = v___y_5167_;
v___y_5158_ = v___x_5152_;
goto v___jp_5153_;
}
}
else
{
v___y_5154_ = v___y_5168_;
v___y_5155_ = v___y_5166_;
v___y_5156_ = v_isOpenThink_5170_;
v___y_5157_ = v___y_5167_;
v___y_5158_ = v___x_5152_;
goto v___jp_5153_;
}
}
else
{
v___y_5154_ = v___y_5168_;
v___y_5155_ = v___y_5166_;
v___y_5156_ = v_isOpenThink_5170_;
v___y_5157_ = v___y_5167_;
v___y_5158_ = v___x_5152_;
goto v___jp_5153_;
}
}
else
{
v___y_5154_ = v___y_5168_;
v___y_5155_ = v___y_5166_;
v___y_5156_ = v_isOpenThink_5170_;
v___y_5157_ = v___y_5167_;
v___y_5158_ = v___x_5152_;
goto v___jp_5153_;
}
}
v___jp_5181_:
{
uint8_t v_isDuplicate_5183_;
v_isDuplicate_5183_ = lean_uint64_dec_le(v_incomingSeq_5109_, v_lastAppliedSeq_5108_);
if (v_isDuplicate_5183_ == 0)
{
uint64_t v___x_5184_; uint64_t v___x_5185_; uint8_t v___x_5186_;
v___x_5184_ = lean_uint64_sub(v_incomingSeq_5109_, v_lastAppliedSeq_5108_);
v___x_5185_ = 1ULL;
v___x_5186_ = lean_uint64_dec_eq(v___x_5184_, v___x_5185_);
v___y_5166_ = v_isDuplicate_5183_;
v___y_5167_ = v___y_5182_;
v___y_5168_ = v___x_5186_;
goto v___jp_5165_;
}
else
{
uint8_t v___x_5187_;
v___x_5187_ = 0;
v___y_5166_ = v_isDuplicate_5183_;
v___y_5167_ = v___y_5182_;
v___y_5168_ = v___x_5187_;
goto v___jp_5165_;
}
}
}
}

LEAN_EXPORT uint64_t orb_outbox_crash_reconcile_step(uint32_t v_durableQueued_5204_, uint32_t v_durableAcked_5205_, uint32_t v_volatileInFlight_5206_, uint64_t v_leaseBootEpoch_5207_, uint64_t v_nodeBootEpoch_5208_, uint32_t v_volatileLeaseOwner_5209_, uint32_t v_reqOwner_5210_){
_start:
{
uint32_t v___y_5212_; uint32_t v___y_5213_; uint32_t v___y_5220_; uint32_t v___y_5221_; uint32_t v___y_5222_; uint32_t v___y_5223_; uint8_t v_validWal_5226_; uint32_t v___y_5228_; uint32_t v___y_5229_; uint32_t v___y_5230_; uint8_t v___y_5231_; uint32_t v___y_5232_; uint8_t v___y_5240_; uint32_t v___y_5241_; uint32_t v___y_5242_; uint8_t v___y_5243_; uint32_t v___y_5244_; uint8_t v___y_5247_; uint32_t v___y_5248_; uint8_t v___y_5249_; uint32_t v___y_5250_; uint8_t v___y_5255_; uint32_t v___y_5256_; uint32_t v___y_5257_; uint32_t v___y_5258_; uint32_t v___y_5261_; uint8_t v___y_5262_; uint32_t v___y_5263_; uint32_t v___y_5264_; uint32_t v___y_5272_;
v_validWal_5226_ = lean_uint32_dec_le(v_durableAcked_5205_, v_durableQueued_5204_);
if (v_validWal_5226_ == 0)
{
uint32_t v___x_5277_;
v___x_5277_ = 0;
v___y_5272_ = v___x_5277_;
goto v___jp_5271_;
}
else
{
uint32_t v___x_5278_;
v___x_5278_ = lean_uint32_sub(v_durableQueued_5204_, v_durableAcked_5205_);
v___y_5272_ = v___x_5278_;
goto v___jp_5271_;
}
v___jp_5211_:
{
uint64_t v___x_5214_; uint64_t v___x_5215_; uint64_t v___x_5216_; uint64_t v___x_5217_; uint64_t v___x_5218_;
v___x_5214_ = lean_uint32_to_uint64(v___y_5213_);
v___x_5215_ = lean_uint32_to_uint64(v___y_5212_);
v___x_5216_ = 32ULL;
v___x_5217_ = lean_uint64_shift_left(v___x_5215_, v___x_5216_);
v___x_5218_ = lean_uint64_lor(v___x_5214_, v___x_5217_);
return v___x_5218_;
}
v___jp_5219_:
{
uint32_t v___x_5224_; uint32_t v___x_5225_;
v___x_5224_ = lean_uint32_lor(v___y_5223_, v___y_5222_);
v___x_5225_ = lean_uint32_lor(v___x_5224_, v___y_5221_);
v___y_5212_ = v___y_5220_;
v___y_5213_ = v___x_5225_;
goto v___jp_5211_;
}
v___jp_5227_:
{
if (v_validWal_5226_ == 0)
{
v___y_5212_ = v___y_5229_;
v___y_5213_ = v___y_5228_;
goto v___jp_5211_;
}
else
{
if (v___y_5231_ == 0)
{
uint8_t v___x_5233_;
v___x_5233_ = lean_uint32_dec_eq(v___y_5229_, v___y_5228_);
if (v___x_5233_ == 0)
{
uint32_t v___x_5234_;
v___x_5234_ = 3;
v___y_5220_ = v___y_5229_;
v___y_5221_ = v___y_5230_;
v___y_5222_ = v___y_5232_;
v___y_5223_ = v___x_5234_;
goto v___jp_5219_;
}
else
{
uint32_t v___x_5235_;
v___x_5235_ = 2;
v___y_5220_ = v___y_5229_;
v___y_5221_ = v___y_5230_;
v___y_5222_ = v___y_5232_;
v___y_5223_ = v___x_5235_;
goto v___jp_5219_;
}
}
else
{
uint32_t v___x_5236_; uint32_t v___x_5237_; uint32_t v___x_5238_;
v___x_5236_ = 257;
v___x_5237_ = lean_uint32_lor(v___x_5236_, v___y_5232_);
v___x_5238_ = lean_uint32_lor(v___x_5237_, v___y_5230_);
v___y_5212_ = v___y_5229_;
v___y_5213_ = v___x_5238_;
goto v___jp_5211_;
}
}
}
v___jp_5239_:
{
if (v___y_5240_ == 0)
{
v___y_5228_ = v___y_5241_;
v___y_5229_ = v___y_5242_;
v___y_5230_ = v___y_5244_;
v___y_5231_ = v___y_5243_;
v___y_5232_ = v___y_5241_;
goto v___jp_5227_;
}
else
{
uint32_t v___x_5245_;
v___x_5245_ = 512;
v___y_5228_ = v___y_5241_;
v___y_5229_ = v___y_5242_;
v___y_5230_ = v___y_5244_;
v___y_5231_ = v___y_5243_;
v___y_5232_ = v___x_5245_;
goto v___jp_5227_;
}
}
v___jp_5246_:
{
uint32_t v___x_5251_; uint8_t v___x_5252_;
v___x_5251_ = 0;
v___x_5252_ = lean_uint32_dec_eq(v___y_5250_, v___x_5251_);
if (v___x_5252_ == 0)
{
uint32_t v___x_5253_;
v___x_5253_ = 1024;
v___y_5240_ = v___y_5247_;
v___y_5241_ = v___x_5251_;
v___y_5242_ = v___y_5248_;
v___y_5243_ = v___y_5249_;
v___y_5244_ = v___x_5253_;
goto v___jp_5239_;
}
else
{
v___y_5240_ = v___y_5247_;
v___y_5241_ = v___x_5251_;
v___y_5242_ = v___y_5248_;
v___y_5243_ = v___y_5249_;
v___y_5244_ = v___x_5251_;
goto v___jp_5239_;
}
}
v___jp_5254_:
{
uint8_t v___x_5259_;
v___x_5259_ = lean_uint32_dec_lt(v___y_5257_, v___y_5258_);
if (v___x_5259_ == 0)
{
v___y_5247_ = v___y_5255_;
v___y_5248_ = v___y_5258_;
v___y_5249_ = v___x_5259_;
v___y_5250_ = v___y_5256_;
goto v___jp_5246_;
}
else
{
v___y_5247_ = v___y_5255_;
v___y_5248_ = v___y_5258_;
v___y_5249_ = v___x_5259_;
v___y_5250_ = v_reqOwner_5210_;
goto v___jp_5246_;
}
}
v___jp_5260_:
{
if (v_validWal_5226_ == 0)
{
v___y_5247_ = v___y_5262_;
v___y_5248_ = v___y_5263_;
v___y_5249_ = v_validWal_5226_;
v___y_5250_ = v___y_5261_;
goto v___jp_5246_;
}
else
{
uint32_t v___x_5265_; uint8_t v___x_5266_;
v___x_5265_ = 0;
v___x_5266_ = lean_uint32_dec_lt(v___x_5265_, v___y_5263_);
if (v___x_5266_ == 0)
{
v___y_5247_ = v___y_5262_;
v___y_5248_ = v___y_5263_;
v___y_5249_ = v___x_5266_;
v___y_5250_ = v___y_5261_;
goto v___jp_5246_;
}
else
{
uint8_t v___x_5267_;
v___x_5267_ = lean_uint32_dec_eq(v_reqOwner_5210_, v___x_5265_);
if (v___x_5267_ == 0)
{
uint8_t v___x_5268_;
v___x_5268_ = lean_uint32_dec_eq(v___y_5261_, v___x_5265_);
if (v___x_5268_ == 0)
{
uint8_t v___x_5269_;
v___x_5269_ = lean_uint32_dec_eq(v___y_5261_, v_reqOwner_5210_);
if (v___x_5269_ == 0)
{
v___y_5247_ = v___y_5262_;
v___y_5248_ = v___y_5263_;
v___y_5249_ = v___x_5269_;
v___y_5250_ = v___y_5261_;
goto v___jp_5246_;
}
else
{
v___y_5255_ = v___y_5262_;
v___y_5256_ = v___y_5261_;
v___y_5257_ = v___y_5264_;
v___y_5258_ = v___y_5263_;
goto v___jp_5254_;
}
}
else
{
v___y_5255_ = v___y_5262_;
v___y_5256_ = v___y_5261_;
v___y_5257_ = v___y_5264_;
v___y_5258_ = v___y_5263_;
goto v___jp_5254_;
}
}
else
{
uint8_t v___x_5270_;
v___x_5270_ = 0;
v___y_5247_ = v___y_5262_;
v___y_5248_ = v___y_5263_;
v___y_5249_ = v___x_5270_;
v___y_5250_ = v___y_5261_;
goto v___jp_5246_;
}
}
}
}
v___jp_5271_:
{
uint8_t v___x_5273_;
v___x_5273_ = lean_uint64_dec_eq(v_leaseBootEpoch_5207_, v_nodeBootEpoch_5208_);
if (v___x_5273_ == 0)
{
uint8_t v___x_5274_; uint32_t v___x_5275_;
v___x_5274_ = 1;
v___x_5275_ = 0;
v___y_5261_ = v___x_5275_;
v___y_5262_ = v___x_5274_;
v___y_5263_ = v___y_5272_;
v___y_5264_ = v___x_5275_;
goto v___jp_5260_;
}
else
{
uint8_t v___x_5276_;
v___x_5276_ = 0;
v___y_5261_ = v_volatileLeaseOwner_5209_;
v___y_5262_ = v___x_5276_;
v___y_5263_ = v___y_5272_;
v___y_5264_ = v_volatileInFlight_5206_;
goto v___jp_5260_;
}
}
}
}

LEAN_EXPORT uint64_t orb_provider_attempt_step(uint32_t v_pinnedAccountId_5295_, uint32_t v_candidateAccountId_5296_, uint32_t v_attemptsUsed_5297_, uint32_t v_retryBudget_5298_, uint8_t v_firstByteCommitted_5299_, uint8_t v_failureKind_5300_, uint64_t v_upstreamNowEpoch_5301_, uint64_t v_cooldownUntilEpoch_5302_, uint64_t v_upstreamDeadline_5303_, uint8_t v_authValid_5304_){
_start:
{
uint32_t v___y_5306_; uint32_t v___y_5307_; uint32_t v___y_5314_; uint32_t v___y_5315_; uint8_t v___y_5319_; uint8_t v___y_5320_; uint8_t v___y_5321_; uint8_t v___y_5322_; uint8_t v___y_5323_; uint32_t v___y_5324_; uint8_t v___x_5338_; uint8_t v___x_5339_; uint8_t v___y_5341_; uint8_t v___y_5342_; uint8_t v___y_5343_; uint8_t v___y_5344_; uint32_t v___y_5345_; uint8_t v___y_5346_; uint8_t v___y_5350_; uint8_t v___y_5351_; uint8_t v___y_5352_; uint32_t v___y_5353_; uint8_t v___y_5354_; uint8_t v___y_5357_; uint8_t v___y_5358_; uint32_t v___y_5359_; uint8_t v___y_5360_; uint8_t v___y_5361_; uint8_t v___y_5366_; uint32_t v___y_5367_; uint8_t v___y_5368_; uint8_t v___y_5369_; uint32_t v___y_5373_; uint8_t v___y_5374_; uint32_t v___y_5380_;
v___x_5338_ = 1;
v___x_5339_ = lean_uint8_dec_eq(v_firstByteCommitted_5299_, v___x_5338_);
if (v___x_5339_ == 0)
{
uint8_t v___x_5388_; uint8_t v___x_5389_;
v___x_5388_ = 3;
v___x_5389_ = lean_uint8_dec_eq(v_failureKind_5300_, v___x_5388_);
if (v___x_5389_ == 0)
{
uint32_t v___x_5390_;
v___x_5390_ = 0;
v___y_5380_ = v___x_5390_;
goto v___jp_5379_;
}
else
{
goto v___jp_5386_;
}
}
else
{
goto v___jp_5386_;
}
v___jp_5305_:
{
uint64_t v___x_5308_; uint64_t v___x_5309_; uint64_t v___x_5310_; uint64_t v___x_5311_; uint64_t v___x_5312_;
v___x_5308_ = lean_uint32_to_uint64(v___y_5307_);
v___x_5309_ = lean_uint32_to_uint64(v___y_5306_);
v___x_5310_ = 32ULL;
v___x_5311_ = lean_uint64_shift_left(v___x_5309_, v___x_5310_);
v___x_5312_ = lean_uint64_lor(v___x_5308_, v___x_5311_);
return v___x_5312_;
}
v___jp_5313_:
{
uint32_t v___x_5316_; uint32_t v___x_5317_;
v___x_5316_ = 257;
v___x_5317_ = lean_uint32_lor(v___x_5316_, v___y_5314_);
v___y_5306_ = v___y_5315_;
v___y_5307_ = v___x_5317_;
goto v___jp_5305_;
}
v___jp_5318_:
{
if (v___y_5323_ == 0)
{
uint32_t v___x_5325_; uint32_t v___x_5326_;
v___x_5325_ = 4;
v___x_5326_ = lean_uint32_lor(v___x_5325_, v___y_5324_);
v___y_5306_ = v_attemptsUsed_5297_;
v___y_5307_ = v___x_5326_;
goto v___jp_5305_;
}
else
{
if (v___y_5320_ == 0)
{
uint32_t v___x_5327_; uint32_t v___x_5328_;
v___x_5327_ = 5;
v___x_5328_ = lean_uint32_lor(v___x_5327_, v___y_5324_);
v___y_5306_ = v_attemptsUsed_5297_;
v___y_5307_ = v___x_5328_;
goto v___jp_5305_;
}
else
{
if (v___y_5321_ == 0)
{
uint32_t v___x_5329_; uint32_t v___x_5330_;
v___x_5329_ = 6;
v___x_5330_ = lean_uint32_lor(v___x_5329_, v___y_5324_);
v___y_5306_ = v_attemptsUsed_5297_;
v___y_5307_ = v___x_5330_;
goto v___jp_5305_;
}
else
{
if (v___y_5319_ == 0)
{
uint32_t v___x_5331_; uint32_t v___x_5332_;
v___x_5331_ = 7;
v___x_5332_ = lean_uint32_lor(v___x_5331_, v___y_5324_);
v___y_5306_ = v_attemptsUsed_5297_;
v___y_5307_ = v___x_5332_;
goto v___jp_5305_;
}
else
{
if (v___y_5322_ == 0)
{
v___y_5314_ = v___y_5324_;
v___y_5315_ = v_attemptsUsed_5297_;
goto v___jp_5313_;
}
else
{
uint32_t v___x_5333_; uint8_t v___x_5334_;
v___x_5333_ = 4294967294;
v___x_5334_ = lean_uint32_dec_le(v_attemptsUsed_5297_, v___x_5333_);
if (v___x_5334_ == 0)
{
uint32_t v___x_5335_;
v___x_5335_ = 4294967295;
v___y_5314_ = v___y_5324_;
v___y_5315_ = v___x_5335_;
goto v___jp_5313_;
}
else
{
uint32_t v___x_5336_; uint32_t v___x_5337_;
v___x_5336_ = 1;
v___x_5337_ = lean_uint32_add(v_attemptsUsed_5297_, v___x_5336_);
v___y_5314_ = v___y_5324_;
v___y_5315_ = v___x_5337_;
goto v___jp_5313_;
}
}
}
}
}
}
}
v___jp_5340_:
{
if (v___x_5339_ == 0)
{
v___y_5319_ = v___y_5346_;
v___y_5320_ = v___y_5341_;
v___y_5321_ = v___y_5342_;
v___y_5322_ = v___y_5343_;
v___y_5323_ = v___y_5344_;
v___y_5324_ = v___y_5345_;
goto v___jp_5318_;
}
else
{
if (v___y_5343_ == 0)
{
v___y_5319_ = v___y_5346_;
v___y_5320_ = v___y_5341_;
v___y_5321_ = v___y_5342_;
v___y_5322_ = v___y_5343_;
v___y_5323_ = v___y_5344_;
v___y_5324_ = v___y_5345_;
goto v___jp_5318_;
}
else
{
uint32_t v___x_5347_; uint32_t v___x_5348_;
v___x_5347_ = 3;
v___x_5348_ = lean_uint32_lor(v___x_5347_, v___y_5345_);
v___y_5306_ = v_attemptsUsed_5297_;
v___y_5307_ = v___x_5348_;
goto v___jp_5305_;
}
}
}
v___jp_5349_:
{
uint8_t v___x_5355_;
v___x_5355_ = lean_uint32_dec_lt(v_attemptsUsed_5297_, v_retryBudget_5298_);
v___y_5341_ = v___y_5350_;
v___y_5342_ = v___y_5351_;
v___y_5343_ = v___y_5354_;
v___y_5344_ = v___y_5352_;
v___y_5345_ = v___y_5353_;
v___y_5346_ = v___x_5355_;
goto v___jp_5340_;
}
v___jp_5356_:
{
uint8_t v___x_5362_;
v___x_5362_ = lean_uint8_dec_eq(v_failureKind_5300_, v___x_5338_);
if (v___x_5362_ == 0)
{
uint8_t v___x_5363_;
v___x_5363_ = lean_uint8_dec_eq(v_failureKind_5300_, v___y_5360_);
if (v___x_5363_ == 0)
{
uint8_t v___x_5364_;
v___x_5364_ = lean_uint32_dec_le(v_attemptsUsed_5297_, v_retryBudget_5298_);
v___y_5341_ = v___y_5357_;
v___y_5342_ = v___y_5361_;
v___y_5343_ = v___x_5363_;
v___y_5344_ = v___y_5358_;
v___y_5345_ = v___y_5359_;
v___y_5346_ = v___x_5364_;
goto v___jp_5340_;
}
else
{
v___y_5350_ = v___y_5357_;
v___y_5351_ = v___y_5361_;
v___y_5352_ = v___y_5358_;
v___y_5353_ = v___y_5359_;
v___y_5354_ = v___x_5363_;
goto v___jp_5349_;
}
}
else
{
v___y_5350_ = v___y_5357_;
v___y_5351_ = v___y_5361_;
v___y_5352_ = v___y_5358_;
v___y_5353_ = v___y_5359_;
v___y_5354_ = v___x_5362_;
goto v___jp_5349_;
}
}
v___jp_5365_:
{
uint8_t v___x_5370_;
v___x_5370_ = lean_uint64_dec_lt(v_upstreamNowEpoch_5301_, v_upstreamDeadline_5303_);
if (v___x_5370_ == 0)
{
v___y_5357_ = v___y_5369_;
v___y_5358_ = v___y_5366_;
v___y_5359_ = v___y_5367_;
v___y_5360_ = v___y_5368_;
v___y_5361_ = v___x_5370_;
goto v___jp_5356_;
}
else
{
uint8_t v___x_5371_;
v___x_5371_ = lean_uint8_dec_eq(v_authValid_5304_, v___x_5338_);
v___y_5357_ = v___y_5369_;
v___y_5358_ = v___y_5366_;
v___y_5359_ = v___y_5367_;
v___y_5360_ = v___y_5368_;
v___y_5361_ = v___x_5371_;
goto v___jp_5356_;
}
}
v___jp_5372_:
{
uint8_t v___x_5375_; uint8_t v___x_5376_;
v___x_5375_ = 2;
v___x_5376_ = lean_uint8_dec_eq(v_failureKind_5300_, v___x_5375_);
if (v___x_5376_ == 0)
{
uint8_t v___x_5377_;
v___x_5377_ = lean_uint64_dec_le(v_cooldownUntilEpoch_5302_, v_upstreamNowEpoch_5301_);
v___y_5366_ = v___y_5374_;
v___y_5367_ = v___y_5373_;
v___y_5368_ = v___x_5375_;
v___y_5369_ = v___x_5377_;
goto v___jp_5365_;
}
else
{
uint8_t v___x_5378_;
v___x_5378_ = 0;
v___y_5366_ = v___y_5374_;
v___y_5367_ = v___y_5373_;
v___y_5368_ = v___x_5375_;
v___y_5369_ = v___x_5378_;
goto v___jp_5365_;
}
}
v___jp_5379_:
{
uint32_t v___x_5381_; uint8_t v___x_5382_;
v___x_5381_ = 0;
v___x_5382_ = lean_uint32_dec_eq(v_candidateAccountId_5296_, v___x_5381_);
if (v___x_5382_ == 0)
{
uint8_t v___x_5383_;
v___x_5383_ = lean_uint32_dec_eq(v_pinnedAccountId_5295_, v___x_5381_);
if (v___x_5383_ == 0)
{
uint8_t v___x_5384_;
v___x_5384_ = lean_uint32_dec_eq(v_candidateAccountId_5296_, v_pinnedAccountId_5295_);
v___y_5373_ = v___y_5380_;
v___y_5374_ = v___x_5384_;
goto v___jp_5372_;
}
else
{
v___y_5373_ = v___y_5380_;
v___y_5374_ = v___x_5383_;
goto v___jp_5372_;
}
}
else
{
uint8_t v___x_5385_;
v___x_5385_ = 0;
v___y_5373_ = v___y_5380_;
v___y_5374_ = v___x_5385_;
goto v___jp_5372_;
}
}
v___jp_5386_:
{
uint32_t v___x_5387_;
v___x_5387_ = 512;
v___y_5380_ = v___x_5387_;
goto v___jp_5379_;
}
}
}

LEAN_EXPORT uint32_t orb_auth_toctou_execute_step(uint8_t v_principalKind_5413_, uint8_t v_bunkerState_5414_, uint32_t v_observedTargetId_5415_, uint32_t v_execTargetId_5416_, uint64_t v_observedLeaseEpoch_5417_, uint64_t v_liveLeaseEpoch_5418_, uint64_t v_nowTick_5419_, uint64_t v_expiryTick_5420_, uint64_t v_observedDigest_5421_, uint64_t v_execDigest_5422_){
_start:
{
uint8_t v___x_5423_; uint8_t v___x_5424_;
v___x_5423_ = 0;
v___x_5424_ = lean_uint8_dec_eq(v_bunkerState_5414_, v___x_5423_);
if (v___x_5424_ == 0)
{
uint32_t v___x_5425_;
v___x_5425_ = 513;
return v___x_5425_;
}
else
{
uint8_t v___x_5426_; uint8_t v___x_5427_;
v___x_5426_ = 1;
v___x_5427_ = lean_uint8_dec_le(v___x_5426_, v_principalKind_5413_);
if (v___x_5427_ == 0)
{
uint32_t v___x_5428_;
v___x_5428_ = 514;
return v___x_5428_;
}
else
{
uint8_t v___x_5429_; uint8_t v___x_5430_;
v___x_5429_ = 3;
v___x_5430_ = lean_uint8_dec_le(v_principalKind_5413_, v___x_5429_);
if (v___x_5430_ == 0)
{
uint32_t v___x_5431_;
v___x_5431_ = 514;
return v___x_5431_;
}
else
{
uint8_t v___x_5432_;
v___x_5432_ = lean_uint64_dec_lt(v_nowTick_5419_, v_expiryTick_5420_);
if (v___x_5432_ == 0)
{
uint32_t v___x_5433_;
v___x_5433_ = 515;
return v___x_5433_;
}
else
{
uint64_t v___x_5434_; uint8_t v___x_5435_;
v___x_5434_ = 0ULL;
v___x_5435_ = lean_uint64_dec_eq(v_observedLeaseEpoch_5417_, v___x_5434_);
if (v___x_5435_ == 0)
{
uint8_t v___x_5436_;
v___x_5436_ = lean_uint64_dec_eq(v_observedLeaseEpoch_5417_, v_liveLeaseEpoch_5418_);
if (v___x_5436_ == 0)
{
uint32_t v___x_5437_;
v___x_5437_ = 516;
return v___x_5437_;
}
else
{
uint32_t v___x_5438_; uint8_t v___x_5439_;
v___x_5438_ = 0;
v___x_5439_ = lean_uint32_dec_eq(v_observedTargetId_5415_, v___x_5438_);
if (v___x_5439_ == 0)
{
uint8_t v___x_5440_;
v___x_5440_ = lean_uint32_dec_eq(v_observedTargetId_5415_, v_execTargetId_5416_);
if (v___x_5440_ == 0)
{
uint32_t v___x_5441_;
v___x_5441_ = 517;
return v___x_5441_;
}
else
{
uint8_t v___x_5442_;
v___x_5442_ = lean_uint64_dec_eq(v_observedDigest_5421_, v___x_5434_);
if (v___x_5442_ == 0)
{
uint8_t v___x_5443_;
v___x_5443_ = lean_uint64_dec_eq(v_observedDigest_5421_, v_execDigest_5422_);
if (v___x_5443_ == 0)
{
uint32_t v___x_5444_;
v___x_5444_ = 518;
return v___x_5444_;
}
else
{
uint32_t v___x_5445_;
v___x_5445_ = 257;
return v___x_5445_;
}
}
else
{
uint32_t v___x_5446_;
v___x_5446_ = 518;
return v___x_5446_;
}
}
}
else
{
uint32_t v___x_5447_;
v___x_5447_ = 517;
return v___x_5447_;
}
}
}
else
{
uint32_t v___x_5448_;
v___x_5448_ = 516;
return v___x_5448_;
}
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_resource_ledger_step(uint8_t v_opKind_5471_, uint32_t v_reservedSlots_5472_, uint32_t v_activeSlots_5473_, uint32_t v_maxSlots_5474_, uint64_t v_spentCents_5475_, uint64_t v_costDeltaCents_5476_, uint64_t v_budgetCents_5477_, uint64_t v_nowTick_5478_, uint64_t v_ttlExpiryTick_5479_){
_start:
{
uint32_t v___y_5481_; uint32_t v___y_5482_; uint32_t v___y_5483_; uint32_t v___y_5496_; uint8_t v___y_5497_; uint32_t v___y_5498_; uint32_t v___y_5499_; uint8_t v___y_5500_; uint8_t v_activeFits_5509_; uint8_t v___x_5510_; uint8_t v___y_5512_; uint8_t v___y_5513_; uint32_t v___y_5514_; uint8_t v___y_5515_; uint8_t v___y_5516_; uint8_t v___y_5517_; uint32_t v___y_5518_; uint32_t v___y_5519_; uint8_t v___y_5521_; uint8_t v___y_5522_; uint8_t v___y_5523_; uint8_t v___y_5524_; uint8_t v___y_5525_; uint32_t v___y_5526_; uint32_t v___y_5527_; uint8_t v___y_5531_; uint8_t v___y_5532_; uint8_t v___y_5533_; uint8_t v___y_5534_; uint8_t v___y_5535_; uint32_t v___y_5536_; uint32_t v___y_5537_; uint8_t v___y_5541_; uint8_t v___y_5542_; uint8_t v___y_5543_; uint8_t v___y_5544_; uint8_t v___y_5545_; uint32_t v___y_5546_; uint8_t v___y_5550_; uint8_t v___y_5551_; uint8_t v___y_5552_; uint8_t v___y_5553_; uint32_t v___y_5554_; uint8_t v___y_5555_; uint8_t v___y_5559_; uint8_t v___y_5560_; uint8_t v___y_5561_; uint8_t v___y_5562_; uint8_t v___y_5563_; uint32_t v___y_5564_; uint8_t v___y_5565_; uint8_t v___y_5569_; uint8_t v___y_5570_; uint8_t v___y_5571_; uint8_t v___y_5572_; uint8_t v___y_5573_; uint32_t v___y_5574_; uint8_t v___y_5575_; uint8_t v___y_5579_; uint8_t v___y_5580_; uint8_t v___y_5581_; uint8_t v___y_5582_; uint8_t v___y_5583_; uint32_t v___y_5584_; uint8_t v___y_5585_; uint8_t v___y_5589_; uint32_t v___y_5590_; uint8_t v___y_5591_; uint8_t v___y_5601_; uint32_t v___y_5602_; uint64_t v___y_5603_; uint32_t v___y_5606_; uint8_t v___y_5607_; uint8_t v___y_5608_; uint32_t v___y_5612_;
v_activeFits_5509_ = lean_uint32_dec_le(v_activeSlots_5473_, v_maxSlots_5474_);
v___x_5510_ = 1;
if (v_activeFits_5509_ == 0)
{
uint32_t v___x_5615_;
v___x_5615_ = 0;
v___y_5612_ = v___x_5615_;
goto v___jp_5611_;
}
else
{
uint32_t v___x_5616_;
v___x_5616_ = lean_uint32_sub(v_maxSlots_5474_, v_activeSlots_5473_);
v___y_5612_ = v___x_5616_;
goto v___jp_5611_;
}
v___jp_5480_:
{
uint32_t v___x_5484_; uint32_t v___x_5485_; uint32_t v___x_5486_; uint32_t v___x_5487_; uint32_t v___x_5488_; uint32_t v_hi32_5489_; uint64_t v___x_5490_; uint64_t v___x_5491_; uint64_t v___x_5492_; uint64_t v___x_5493_; uint64_t v___x_5494_;
v___x_5484_ = 65535;
v___x_5485_ = lean_uint32_land(v___y_5482_, v___x_5484_);
v___x_5486_ = lean_uint32_land(v___y_5481_, v___x_5484_);
v___x_5487_ = 16;
v___x_5488_ = lean_uint32_shift_left(v___x_5486_, v___x_5487_);
v_hi32_5489_ = lean_uint32_lor(v___x_5485_, v___x_5488_);
v___x_5490_ = lean_uint32_to_uint64(v___y_5483_);
v___x_5491_ = lean_uint32_to_uint64(v_hi32_5489_);
v___x_5492_ = 32ULL;
v___x_5493_ = lean_uint64_shift_left(v___x_5491_, v___x_5492_);
v___x_5494_ = lean_uint64_lor(v___x_5490_, v___x_5493_);
return v___x_5494_;
}
v___jp_5495_:
{
if (v___y_5497_ == 0)
{
v___y_5481_ = v___y_5496_;
v___y_5482_ = v___y_5498_;
v___y_5483_ = v___y_5499_;
goto v___jp_5480_;
}
else
{
if (v___y_5500_ == 0)
{
uint32_t v___x_5501_;
v___x_5501_ = 2;
v___y_5481_ = v___y_5496_;
v___y_5482_ = v___y_5498_;
v___y_5483_ = v___x_5501_;
goto v___jp_5480_;
}
else
{
uint32_t v___x_5502_; uint32_t v___x_5503_; uint32_t v___x_5504_; uint32_t v___x_5505_; uint32_t v___x_5506_; uint32_t v___x_5507_; uint32_t v___x_5508_;
v___x_5502_ = 257;
v___x_5503_ = lean_uint8_to_uint32(v_opKind_5471_);
v___x_5504_ = 255;
v___x_5505_ = lean_uint32_land(v___x_5503_, v___x_5504_);
v___x_5506_ = 1;
v___x_5507_ = lean_uint32_shift_left(v___x_5505_, v___x_5506_);
v___x_5508_ = lean_uint32_lor(v___x_5502_, v___x_5507_);
v___y_5481_ = v___y_5496_;
v___y_5482_ = v___y_5498_;
v___y_5483_ = v___x_5508_;
goto v___jp_5480_;
}
}
}
v___jp_5511_:
{
if (v___y_5515_ == 0)
{
if (v___y_5517_ == 0)
{
if (v___y_5516_ == 0)
{
v___y_5496_ = v___y_5519_;
v___y_5497_ = v___y_5512_;
v___y_5498_ = v___y_5514_;
v___y_5499_ = v___y_5518_;
v___y_5500_ = v___y_5513_;
goto v___jp_5495_;
}
else
{
v___y_5496_ = v___y_5519_;
v___y_5497_ = v___y_5512_;
v___y_5498_ = v___y_5514_;
v___y_5499_ = v___y_5518_;
v___y_5500_ = v___x_5510_;
goto v___jp_5495_;
}
}
else
{
v___y_5496_ = v___y_5519_;
v___y_5497_ = v___y_5512_;
v___y_5498_ = v___y_5514_;
v___y_5499_ = v___y_5518_;
v___y_5500_ = v___x_5510_;
goto v___jp_5495_;
}
}
else
{
v___y_5496_ = v___y_5519_;
v___y_5497_ = v___y_5512_;
v___y_5498_ = v___y_5514_;
v___y_5499_ = v___y_5518_;
v___y_5500_ = v___x_5510_;
goto v___jp_5495_;
}
}
v___jp_5520_:
{
if (v___y_5524_ == 0)
{
v___y_5512_ = v___y_5521_;
v___y_5513_ = v___y_5522_;
v___y_5514_ = v___y_5527_;
v___y_5515_ = v___y_5523_;
v___y_5516_ = v___y_5524_;
v___y_5517_ = v___y_5525_;
v___y_5518_ = v___y_5526_;
v___y_5519_ = v_activeSlots_5473_;
goto v___jp_5511_;
}
else
{
uint32_t v___x_5528_; uint32_t v___x_5529_;
v___x_5528_ = 1;
v___x_5529_ = lean_uint32_sub(v_activeSlots_5473_, v___x_5528_);
v___y_5512_ = v___y_5521_;
v___y_5513_ = v___y_5522_;
v___y_5514_ = v___y_5527_;
v___y_5515_ = v___y_5523_;
v___y_5516_ = v___y_5524_;
v___y_5517_ = v___y_5525_;
v___y_5518_ = v___y_5526_;
v___y_5519_ = v___x_5529_;
goto v___jp_5511_;
}
}
v___jp_5530_:
{
if (v___y_5535_ == 0)
{
v___y_5521_ = v___y_5531_;
v___y_5522_ = v___y_5532_;
v___y_5523_ = v___y_5533_;
v___y_5524_ = v___y_5534_;
v___y_5525_ = v___y_5535_;
v___y_5526_ = v___y_5536_;
v___y_5527_ = v___y_5537_;
goto v___jp_5520_;
}
else
{
uint32_t v___x_5538_; uint32_t v___x_5539_;
v___x_5538_ = 1;
v___x_5539_ = lean_uint32_add(v_activeSlots_5473_, v___x_5538_);
v___y_5512_ = v___y_5531_;
v___y_5513_ = v___y_5532_;
v___y_5514_ = v___y_5537_;
v___y_5515_ = v___y_5533_;
v___y_5516_ = v___y_5534_;
v___y_5517_ = v___y_5535_;
v___y_5518_ = v___y_5536_;
v___y_5519_ = v___x_5539_;
goto v___jp_5511_;
}
}
v___jp_5540_:
{
uint32_t v___x_5547_; uint32_t v___x_5548_;
v___x_5547_ = 1;
v___x_5548_ = lean_uint32_sub(v_reservedSlots_5472_, v___x_5547_);
v___y_5531_ = v___y_5541_;
v___y_5532_ = v___y_5542_;
v___y_5533_ = v___y_5543_;
v___y_5534_ = v___y_5544_;
v___y_5535_ = v___y_5545_;
v___y_5536_ = v___y_5546_;
v___y_5537_ = v___x_5548_;
goto v___jp_5530_;
}
v___jp_5549_:
{
if (v___y_5551_ == 0)
{
if (v___y_5553_ == 0)
{
if (v___y_5555_ == 0)
{
v___y_5521_ = v___y_5550_;
v___y_5522_ = v___y_5555_;
v___y_5523_ = v___y_5551_;
v___y_5524_ = v___y_5552_;
v___y_5525_ = v___y_5553_;
v___y_5526_ = v___y_5554_;
v___y_5527_ = v_reservedSlots_5472_;
goto v___jp_5520_;
}
else
{
v___y_5541_ = v___y_5550_;
v___y_5542_ = v___y_5555_;
v___y_5543_ = v___y_5551_;
v___y_5544_ = v___y_5552_;
v___y_5545_ = v___y_5553_;
v___y_5546_ = v___y_5554_;
goto v___jp_5540_;
}
}
else
{
v___y_5541_ = v___y_5550_;
v___y_5542_ = v___y_5555_;
v___y_5543_ = v___y_5551_;
v___y_5544_ = v___y_5552_;
v___y_5545_ = v___y_5553_;
v___y_5546_ = v___y_5554_;
goto v___jp_5540_;
}
}
else
{
uint32_t v___x_5556_; uint32_t v___x_5557_;
v___x_5556_ = 1;
v___x_5557_ = lean_uint32_add(v_reservedSlots_5472_, v___x_5556_);
v___y_5531_ = v___y_5550_;
v___y_5532_ = v___y_5555_;
v___y_5533_ = v___y_5551_;
v___y_5534_ = v___y_5552_;
v___y_5535_ = v___y_5553_;
v___y_5536_ = v___y_5554_;
v___y_5537_ = v___x_5557_;
goto v___jp_5530_;
}
}
v___jp_5558_:
{
uint8_t v___x_5566_; uint8_t v___x_5567_;
v___x_5566_ = 3;
v___x_5567_ = lean_uint8_dec_eq(v_opKind_5471_, v___x_5566_);
if (v___x_5567_ == 0)
{
v___y_5550_ = v___y_5559_;
v___y_5551_ = v___y_5562_;
v___y_5552_ = v___y_5565_;
v___y_5553_ = v___y_5563_;
v___y_5554_ = v___y_5564_;
v___y_5555_ = v___x_5567_;
goto v___jp_5549_;
}
else
{
if (v___y_5559_ == 0)
{
v___y_5550_ = v___y_5559_;
v___y_5551_ = v___y_5562_;
v___y_5552_ = v___y_5565_;
v___y_5553_ = v___y_5563_;
v___y_5554_ = v___y_5564_;
v___y_5555_ = v___y_5559_;
goto v___jp_5549_;
}
else
{
if (v___y_5560_ == 0)
{
v___y_5550_ = v___y_5559_;
v___y_5551_ = v___y_5562_;
v___y_5552_ = v___y_5565_;
v___y_5553_ = v___y_5563_;
v___y_5554_ = v___y_5564_;
v___y_5555_ = v___y_5560_;
goto v___jp_5549_;
}
else
{
v___y_5550_ = v___y_5559_;
v___y_5551_ = v___y_5562_;
v___y_5552_ = v___y_5565_;
v___y_5553_ = v___y_5563_;
v___y_5554_ = v___y_5564_;
v___y_5555_ = v___y_5561_;
goto v___jp_5549_;
}
}
}
}
v___jp_5568_:
{
uint8_t v___x_5576_; uint8_t v___x_5577_;
v___x_5576_ = 2;
v___x_5577_ = lean_uint8_dec_eq(v_opKind_5471_, v___x_5576_);
if (v___x_5577_ == 0)
{
v___y_5559_ = v___y_5569_;
v___y_5560_ = v___y_5570_;
v___y_5561_ = v___y_5571_;
v___y_5562_ = v___y_5572_;
v___y_5563_ = v___y_5575_;
v___y_5564_ = v___y_5574_;
v___y_5565_ = v___x_5577_;
goto v___jp_5558_;
}
else
{
if (v___y_5569_ == 0)
{
v___y_5559_ = v___y_5569_;
v___y_5560_ = v___y_5570_;
v___y_5561_ = v___y_5571_;
v___y_5562_ = v___y_5572_;
v___y_5563_ = v___y_5575_;
v___y_5564_ = v___y_5574_;
v___y_5565_ = v___y_5569_;
goto v___jp_5558_;
}
else
{
v___y_5559_ = v___y_5569_;
v___y_5560_ = v___y_5570_;
v___y_5561_ = v___y_5571_;
v___y_5562_ = v___y_5572_;
v___y_5563_ = v___y_5575_;
v___y_5564_ = v___y_5574_;
v___y_5565_ = v___y_5573_;
goto v___jp_5558_;
}
}
}
v___jp_5578_:
{
uint8_t v___x_5586_; uint8_t v___x_5587_;
v___x_5586_ = 1;
v___x_5587_ = lean_uint8_dec_eq(v_opKind_5471_, v___x_5586_);
if (v___x_5587_ == 0)
{
v___y_5569_ = v___y_5580_;
v___y_5570_ = v___y_5581_;
v___y_5571_ = v___y_5582_;
v___y_5572_ = v___y_5585_;
v___y_5573_ = v___y_5583_;
v___y_5574_ = v___y_5584_;
v___y_5575_ = v___x_5587_;
goto v___jp_5568_;
}
else
{
if (v___y_5580_ == 0)
{
v___y_5569_ = v___y_5580_;
v___y_5570_ = v___y_5581_;
v___y_5571_ = v___y_5582_;
v___y_5572_ = v___y_5585_;
v___y_5573_ = v___y_5583_;
v___y_5574_ = v___y_5584_;
v___y_5575_ = v___y_5580_;
goto v___jp_5568_;
}
else
{
if (v___y_5581_ == 0)
{
v___y_5569_ = v___y_5580_;
v___y_5570_ = v___y_5581_;
v___y_5571_ = v___y_5582_;
v___y_5572_ = v___y_5585_;
v___y_5573_ = v___y_5583_;
v___y_5574_ = v___y_5584_;
v___y_5575_ = v___y_5581_;
goto v___jp_5568_;
}
else
{
v___y_5569_ = v___y_5580_;
v___y_5570_ = v___y_5581_;
v___y_5571_ = v___y_5582_;
v___y_5572_ = v___y_5585_;
v___y_5573_ = v___y_5583_;
v___y_5574_ = v___y_5584_;
v___y_5575_ = v___y_5579_;
goto v___jp_5568_;
}
}
}
}
v___jp_5588_:
{
uint8_t v_hasFreeSlot_5592_; uint32_t v___x_5593_; uint8_t v_hasReserved_5594_; uint8_t v_hasActive_5595_; uint8_t v_ttlLive_5596_; uint8_t v_ttlExpired_5597_; uint8_t v___x_5598_; uint8_t v___x_5599_;
v_hasFreeSlot_5592_ = lean_uint32_dec_lt(v_reservedSlots_5472_, v___y_5590_);
v___x_5593_ = 0;
v_hasReserved_5594_ = lean_uint32_dec_lt(v___x_5593_, v_reservedSlots_5472_);
v_hasActive_5595_ = lean_uint32_dec_lt(v___x_5593_, v_activeSlots_5473_);
v_ttlLive_5596_ = lean_uint64_dec_lt(v_nowTick_5478_, v_ttlExpiryTick_5479_);
v_ttlExpired_5597_ = lean_uint64_dec_le(v_ttlExpiryTick_5479_, v_nowTick_5478_);
v___x_5598_ = 0;
v___x_5599_ = lean_uint8_dec_eq(v_opKind_5471_, v___x_5598_);
if (v___x_5599_ == 0)
{
v___y_5579_ = v_ttlLive_5596_;
v___y_5580_ = v___y_5589_;
v___y_5581_ = v_hasReserved_5594_;
v___y_5582_ = v_ttlExpired_5597_;
v___y_5583_ = v_hasActive_5595_;
v___y_5584_ = v___x_5593_;
v___y_5585_ = v___x_5599_;
goto v___jp_5578_;
}
else
{
if (v___y_5591_ == 0)
{
v___y_5579_ = v_ttlLive_5596_;
v___y_5580_ = v___y_5589_;
v___y_5581_ = v_hasReserved_5594_;
v___y_5582_ = v_ttlExpired_5597_;
v___y_5583_ = v_hasActive_5595_;
v___y_5584_ = v___x_5593_;
v___y_5585_ = v___y_5591_;
goto v___jp_5578_;
}
else
{
if (v_hasFreeSlot_5592_ == 0)
{
v___y_5579_ = v_ttlLive_5596_;
v___y_5580_ = v___y_5589_;
v___y_5581_ = v_hasReserved_5594_;
v___y_5582_ = v_ttlExpired_5597_;
v___y_5583_ = v_hasActive_5595_;
v___y_5584_ = v___x_5593_;
v___y_5585_ = v_hasFreeSlot_5592_;
goto v___jp_5578_;
}
else
{
v___y_5579_ = v_ttlLive_5596_;
v___y_5580_ = v___y_5589_;
v___y_5581_ = v_hasReserved_5594_;
v___y_5582_ = v_ttlExpired_5597_;
v___y_5583_ = v_hasActive_5595_;
v___y_5584_ = v___x_5593_;
v___y_5585_ = v_ttlLive_5596_;
goto v___jp_5578_;
}
}
}
}
v___jp_5600_:
{
if (v___y_5601_ == 0)
{
v___y_5589_ = v___y_5601_;
v___y_5590_ = v___y_5602_;
v___y_5591_ = v___y_5601_;
goto v___jp_5588_;
}
else
{
uint8_t v___x_5604_;
v___x_5604_ = lean_uint64_dec_le(v_costDeltaCents_5476_, v___y_5603_);
v___y_5589_ = v___y_5601_;
v___y_5590_ = v___y_5602_;
v___y_5591_ = v___x_5604_;
goto v___jp_5588_;
}
}
v___jp_5605_:
{
if (v___y_5607_ == 0)
{
uint64_t v___x_5609_;
v___x_5609_ = 0ULL;
v___y_5601_ = v___y_5608_;
v___y_5602_ = v___y_5606_;
v___y_5603_ = v___x_5609_;
goto v___jp_5600_;
}
else
{
uint64_t v___x_5610_;
v___x_5610_ = lean_uint64_sub(v_budgetCents_5477_, v_spentCents_5475_);
v___y_5601_ = v___y_5608_;
v___y_5602_ = v___y_5606_;
v___y_5603_ = v___x_5610_;
goto v___jp_5600_;
}
}
v___jp_5611_:
{
uint8_t v_budgetValid_5613_;
v_budgetValid_5613_ = lean_uint64_dec_le(v_spentCents_5475_, v_budgetCents_5477_);
if (v_activeFits_5509_ == 0)
{
v___y_5606_ = v___y_5612_;
v___y_5607_ = v_budgetValid_5613_;
v___y_5608_ = v_activeFits_5509_;
goto v___jp_5605_;
}
else
{
uint8_t v_reservedFits_5614_;
v_reservedFits_5614_ = lean_uint32_dec_le(v_reservedSlots_5472_, v___y_5612_);
if (v_reservedFits_5614_ == 0)
{
v___y_5606_ = v___y_5612_;
v___y_5607_ = v_budgetValid_5613_;
v___y_5608_ = v_reservedFits_5614_;
goto v___jp_5605_;
}
else
{
v___y_5606_ = v___y_5612_;
v___y_5607_ = v_budgetValid_5613_;
v___y_5608_ = v_budgetValid_5613_;
goto v___jp_5605_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_stream_bounded_commit_step(uint32_t v_prevLen_5637_, uint32_t v_prevCommit_5638_, uint32_t v_prevCheckpoint_5639_, uint32_t v_newLen_5640_, uint32_t v_rawCommit_5641_, uint32_t v_maxOpenTailBytes_5642_){
_start:
{
uint32_t v___y_5644_; uint32_t v___y_5645_; uint32_t v___x_5651_; uint8_t v_validCap_5652_; uint32_t v___y_5654_; uint8_t v___y_5655_; uint32_t v___y_5656_; uint32_t v___y_5660_; uint8_t v___y_5661_; uint32_t v___y_5662_; uint32_t v___y_5666_; uint32_t v___y_5667_; uint8_t v___y_5668_; uint32_t v___y_5669_; uint32_t v___y_5672_; uint8_t v___y_5673_; uint32_t v___y_5674_; uint8_t v___y_5678_; uint32_t v___y_5679_; uint8_t v___y_5682_; uint32_t v___y_5683_; uint8_t v___y_5686_; uint8_t v___x_5688_;
v___x_5651_ = 0;
v_validCap_5652_ = lean_uint32_dec_lt(v___x_5651_, v_maxOpenTailBytes_5642_);
v___x_5688_ = lean_uint32_dec_le(v_prevCommit_5638_, v_prevCheckpoint_5639_);
if (v___x_5688_ == 0)
{
v___y_5686_ = v___x_5688_;
goto v___jp_5685_;
}
else
{
uint8_t v___x_5689_;
v___x_5689_ = lean_uint32_dec_le(v_prevCheckpoint_5639_, v_prevLen_5637_);
if (v___x_5689_ == 0)
{
v___y_5686_ = v___x_5689_;
goto v___jp_5685_;
}
else
{
uint8_t v___x_5690_;
v___x_5690_ = lean_uint32_dec_le(v_prevLen_5637_, v_newLen_5640_);
v___y_5686_ = v___x_5690_;
goto v___jp_5685_;
}
}
v___jp_5643_:
{
uint64_t v___x_5646_; uint64_t v___x_5647_; uint64_t v___x_5648_; uint64_t v___x_5649_; uint64_t v___x_5650_;
v___x_5646_ = lean_uint32_to_uint64(v___y_5644_);
v___x_5647_ = lean_uint32_to_uint64(v___y_5645_);
v___x_5648_ = 32ULL;
v___x_5649_ = lean_uint64_shift_left(v___x_5647_, v___x_5648_);
v___x_5650_ = lean_uint64_lor(v___x_5646_, v___x_5649_);
return v___x_5650_;
}
v___jp_5653_:
{
if (v_validCap_5652_ == 0)
{
v___y_5644_ = v___x_5651_;
v___y_5645_ = v_prevCheckpoint_5639_;
goto v___jp_5643_;
}
else
{
if (v___y_5655_ == 0)
{
v___y_5644_ = v___x_5651_;
v___y_5645_ = v_prevCheckpoint_5639_;
goto v___jp_5643_;
}
else
{
uint32_t v___x_5657_; uint32_t v___x_5658_;
v___x_5657_ = 257;
v___x_5658_ = lean_uint32_lor(v___x_5657_, v___y_5656_);
v___y_5644_ = v___x_5658_;
v___y_5645_ = v___y_5654_;
goto v___jp_5643_;
}
}
}
v___jp_5659_:
{
uint8_t v___x_5663_;
v___x_5663_ = lean_uint32_dec_lt(v___y_5660_, v___y_5662_);
if (v___x_5663_ == 0)
{
v___y_5654_ = v___y_5662_;
v___y_5655_ = v___y_5661_;
v___y_5656_ = v___x_5651_;
goto v___jp_5653_;
}
else
{
uint32_t v___x_5664_;
v___x_5664_ = 512;
v___y_5654_ = v___y_5662_;
v___y_5655_ = v___y_5661_;
v___y_5656_ = v___x_5664_;
goto v___jp_5653_;
}
}
v___jp_5665_:
{
uint8_t v___x_5670_;
v___x_5670_ = lean_uint32_dec_le(v___y_5667_, v___y_5669_);
if (v___x_5670_ == 0)
{
v___y_5660_ = v___y_5666_;
v___y_5661_ = v___y_5668_;
v___y_5662_ = v___y_5667_;
goto v___jp_5659_;
}
else
{
v___y_5660_ = v___y_5666_;
v___y_5661_ = v___y_5668_;
v___y_5662_ = v___y_5669_;
goto v___jp_5659_;
}
}
v___jp_5671_:
{
uint8_t v___x_5675_;
v___x_5675_ = lean_uint32_dec_le(v_maxOpenTailBytes_5642_, v_newLen_5640_);
if (v___x_5675_ == 0)
{
v___y_5666_ = v___y_5672_;
v___y_5667_ = v___y_5674_;
v___y_5668_ = v___y_5673_;
v___y_5669_ = v___x_5651_;
goto v___jp_5665_;
}
else
{
uint32_t v___x_5676_;
v___x_5676_ = lean_uint32_sub(v_newLen_5640_, v_maxOpenTailBytes_5642_);
v___y_5666_ = v___y_5672_;
v___y_5667_ = v___y_5674_;
v___y_5668_ = v___y_5673_;
v___y_5669_ = v___x_5676_;
goto v___jp_5665_;
}
}
v___jp_5677_:
{
uint8_t v___x_5680_;
v___x_5680_ = lean_uint32_dec_le(v_prevCheckpoint_5639_, v___y_5679_);
if (v___x_5680_ == 0)
{
v___y_5672_ = v___y_5679_;
v___y_5673_ = v___y_5678_;
v___y_5674_ = v_prevCheckpoint_5639_;
goto v___jp_5671_;
}
else
{
v___y_5672_ = v___y_5679_;
v___y_5673_ = v___y_5678_;
v___y_5674_ = v___y_5679_;
goto v___jp_5671_;
}
}
v___jp_5681_:
{
uint8_t v___x_5684_;
v___x_5684_ = lean_uint32_dec_le(v_prevCommit_5638_, v___y_5683_);
if (v___x_5684_ == 0)
{
v___y_5678_ = v___y_5682_;
v___y_5679_ = v_prevCommit_5638_;
goto v___jp_5677_;
}
else
{
v___y_5678_ = v___y_5682_;
v___y_5679_ = v___y_5683_;
goto v___jp_5677_;
}
}
v___jp_5685_:
{
uint8_t v___x_5687_;
v___x_5687_ = lean_uint32_dec_le(v_rawCommit_5641_, v_newLen_5640_);
if (v___x_5687_ == 0)
{
v___y_5682_ = v___y_5686_;
v___y_5683_ = v_newLen_5640_;
goto v___jp_5681_;
}
else
{
v___y_5682_ = v___y_5686_;
v___y_5683_ = v_rawCommit_5641_;
goto v___jp_5681_;
}
}
}
}

LEAN_EXPORT uint32_t orb_vm_cap_admit(uint8_t v_hasPoolOverride_5705_, uint8_t v_hasPoolMax_5706_, uint8_t v_hasProviderMax_5707_, uint8_t v_hasGlobalMax_5708_, uint8_t v_ancestorBlocked_5709_, uint32_t v_sharedActive_5710_, uint32_t v_globalMax_5711_, uint32_t v_poolActive_5712_, uint32_t v_poolMax_5713_, uint32_t v_providerActive_5714_, uint32_t v_providerMax_5715_){
_start:
{
uint8_t v___x_5728_; uint8_t v___x_5729_;
v___x_5728_ = 1;
v___x_5729_ = lean_uint8_dec_eq(v_ancestorBlocked_5709_, v___x_5728_);
if (v___x_5729_ == 0)
{
uint8_t v___x_5730_;
v___x_5730_ = lean_uint8_dec_eq(v_hasPoolOverride_5705_, v___x_5728_);
if (v___x_5730_ == 0)
{
uint8_t v___x_5731_; uint8_t v___x_5732_;
v___x_5731_ = 0;
v___x_5732_ = lean_uint8_dec_eq(v_hasGlobalMax_5708_, v___x_5731_);
if (v___x_5732_ == 0)
{
uint8_t v___x_5733_;
v___x_5733_ = lean_uint32_dec_lt(v_sharedActive_5710_, v_globalMax_5711_);
if (v___x_5733_ == 0)
{
uint32_t v___x_5734_;
v___x_5734_ = 512;
return v___x_5734_;
}
else
{
uint32_t v___x_5735_;
v___x_5735_ = 257;
return v___x_5735_;
}
}
else
{
uint32_t v___x_5736_;
v___x_5736_ = 257;
return v___x_5736_;
}
}
else
{
uint8_t v___x_5737_;
v___x_5737_ = lean_uint8_dec_eq(v_hasPoolMax_5706_, v___x_5728_);
if (v___x_5737_ == 0)
{
uint8_t v___x_5738_;
v___x_5738_ = lean_uint8_dec_eq(v_hasProviderMax_5707_, v___x_5728_);
if (v___x_5738_ == 0)
{
uint32_t v___x_5739_;
v___x_5739_ = 512;
return v___x_5739_;
}
else
{
goto v___jp_5723_;
}
}
else
{
goto v___jp_5723_;
}
}
}
else
{
uint32_t v___x_5740_;
v___x_5740_ = 512;
return v___x_5740_;
}
v___jp_5716_:
{
uint8_t v___x_5717_; uint8_t v___x_5718_;
v___x_5717_ = 0;
v___x_5718_ = lean_uint8_dec_eq(v_hasPoolMax_5706_, v___x_5717_);
if (v___x_5718_ == 0)
{
uint8_t v___x_5719_;
v___x_5719_ = lean_uint32_dec_lt(v_poolActive_5712_, v_poolMax_5713_);
if (v___x_5719_ == 0)
{
uint32_t v___x_5720_;
v___x_5720_ = 512;
return v___x_5720_;
}
else
{
uint32_t v___x_5721_;
v___x_5721_ = 257;
return v___x_5721_;
}
}
else
{
uint32_t v___x_5722_;
v___x_5722_ = 257;
return v___x_5722_;
}
}
v___jp_5723_:
{
uint8_t v___x_5724_; uint8_t v___x_5725_;
v___x_5724_ = 0;
v___x_5725_ = lean_uint8_dec_eq(v_hasProviderMax_5707_, v___x_5724_);
if (v___x_5725_ == 0)
{
uint8_t v___x_5726_;
v___x_5726_ = lean_uint32_dec_lt(v_providerActive_5714_, v_providerMax_5715_);
if (v___x_5726_ == 0)
{
uint32_t v___x_5727_;
v___x_5727_ = 512;
return v___x_5727_;
}
else
{
goto v___jp_5716_;
}
}
else
{
goto v___jp_5716_;
}
}
}
}

LEAN_EXPORT uint32_t orb_slot_bypass_step(uint8_t v_isOperatorForce_5765_, uint8_t v_isAgentCaller_5766_, uint8_t v_isWaitingSlot_5767_, uint32_t v_regularRunning_5768_, uint32_t v_regularMax_5769_, uint32_t v_forcedRunning_5770_, uint32_t v_forcedMax_5771_){
_start:
{
uint8_t v___x_5772_; uint8_t v___x_5773_;
v___x_5772_ = 1;
v___x_5773_ = lean_uint8_dec_eq(v_isOperatorForce_5765_, v___x_5772_);
if (v___x_5773_ == 0)
{
uint8_t v___x_5774_;
v___x_5774_ = lean_uint32_dec_lt(v_regularRunning_5768_, v_regularMax_5769_);
if (v___x_5774_ == 0)
{
uint32_t v___x_5775_;
v___x_5775_ = 512;
return v___x_5775_;
}
else
{
uint32_t v___x_5776_;
v___x_5776_ = 257;
return v___x_5776_;
}
}
else
{
uint8_t v___x_5777_;
v___x_5777_ = lean_uint8_dec_eq(v_isAgentCaller_5766_, v___x_5772_);
if (v___x_5777_ == 0)
{
uint8_t v___x_5778_;
v___x_5778_ = lean_uint8_dec_eq(v_isWaitingSlot_5767_, v___x_5772_);
if (v___x_5778_ == 0)
{
uint32_t v___x_5779_;
v___x_5779_ = 514;
return v___x_5779_;
}
else
{
uint8_t v___x_5780_;
v___x_5780_ = lean_uint32_dec_lt(v_forcedRunning_5770_, v_forcedMax_5771_);
if (v___x_5780_ == 0)
{
uint32_t v___x_5781_;
v___x_5781_ = 512;
return v___x_5781_;
}
else
{
uint32_t v___x_5782_;
v___x_5782_ = 258;
return v___x_5782_;
}
}
}
else
{
uint32_t v___x_5783_;
v___x_5783_ = 513;
return v___x_5783_;
}
}
}
}

LEAN_EXPORT uint64_t orb_node_resize_step(uint8_t v_isOperatorCaller_5800_, uint8_t v_isAgentCaller_5801_, uint8_t v_isStaticNode_5802_, uint32_t v_curCap_5803_, uint32_t v_curDebt_5804_, uint32_t v_idlePermits_5805_, uint32_t v_targetCap_5806_, uint32_t v_maxCap_5807_){
_start:
{
uint32_t v___y_5809_; uint32_t v___y_5810_; uint32_t v___y_5817_; uint32_t v___y_5818_; uint32_t v___y_5819_; uint32_t v___y_5826_; uint8_t v___y_5836_; uint8_t v___y_5837_; uint8_t v___y_5838_; uint8_t v___x_5847_; uint8_t v___y_5849_; uint8_t v___x_5854_;
v___x_5847_ = 1;
v___x_5854_ = lean_uint8_dec_eq(v_isOperatorCaller_5800_, v___x_5847_);
if (v___x_5854_ == 0)
{
v___y_5849_ = v___x_5854_;
goto v___jp_5848_;
}
else
{
uint8_t v___x_5855_;
v___x_5855_ = lean_uint8_dec_eq(v_isAgentCaller_5801_, v___x_5847_);
if (v___x_5855_ == 0)
{
v___y_5849_ = v___x_5854_;
goto v___jp_5848_;
}
else
{
uint8_t v___x_5856_;
v___x_5856_ = 0;
v___y_5849_ = v___x_5856_;
goto v___jp_5848_;
}
}
v___jp_5808_:
{
uint64_t v___x_5811_; uint64_t v___x_5812_; uint64_t v___x_5813_; uint64_t v___x_5814_; uint64_t v___x_5815_;
v___x_5811_ = lean_uint32_to_uint64(v___y_5809_);
v___x_5812_ = lean_uint32_to_uint64(v___y_5810_);
v___x_5813_ = 32ULL;
v___x_5814_ = lean_uint64_shift_left(v___x_5812_, v___x_5813_);
v___x_5815_ = lean_uint64_lor(v___x_5811_, v___x_5814_);
return v___x_5815_;
}
v___jp_5816_:
{
uint32_t v___x_5820_; uint32_t v___x_5821_; uint32_t v___x_5822_; uint8_t v___x_5823_;
v___x_5820_ = lean_uint32_sub(v___y_5818_, v___y_5819_);
v___x_5821_ = 4294967295;
v___x_5822_ = lean_uint32_sub(v___x_5821_, v___x_5820_);
v___x_5823_ = lean_uint32_dec_le(v_curDebt_5804_, v___x_5822_);
if (v___x_5823_ == 0)
{
v___y_5809_ = v___y_5817_;
v___y_5810_ = v___x_5821_;
goto v___jp_5808_;
}
else
{
uint32_t v___x_5824_;
v___x_5824_ = lean_uint32_add(v_curDebt_5804_, v___x_5820_);
v___y_5809_ = v___y_5817_;
v___y_5810_ = v___x_5824_;
goto v___jp_5808_;
}
}
v___jp_5825_:
{
uint8_t v___x_5827_;
v___x_5827_ = lean_uint32_dec_lt(v_curCap_5803_, v_targetCap_5806_);
if (v___x_5827_ == 0)
{
uint8_t v___x_5828_;
v___x_5828_ = lean_uint32_dec_lt(v_targetCap_5806_, v_curCap_5803_);
if (v___x_5828_ == 0)
{
v___y_5809_ = v___y_5826_;
v___y_5810_ = v_curDebt_5804_;
goto v___jp_5808_;
}
else
{
uint32_t v_shrink_5829_; uint8_t v___x_5830_;
v_shrink_5829_ = lean_uint32_sub(v_curCap_5803_, v_targetCap_5806_);
v___x_5830_ = lean_uint32_dec_le(v_shrink_5829_, v_idlePermits_5805_);
if (v___x_5830_ == 0)
{
v___y_5817_ = v___y_5826_;
v___y_5818_ = v_shrink_5829_;
v___y_5819_ = v_idlePermits_5805_;
goto v___jp_5816_;
}
else
{
v___y_5817_ = v___y_5826_;
v___y_5818_ = v_shrink_5829_;
v___y_5819_ = v_shrink_5829_;
goto v___jp_5816_;
}
}
}
else
{
uint32_t v_grow_5831_; uint8_t v___x_5832_;
v_grow_5831_ = lean_uint32_sub(v_targetCap_5806_, v_curCap_5803_);
v___x_5832_ = lean_uint32_dec_le(v_curDebt_5804_, v_grow_5831_);
if (v___x_5832_ == 0)
{
uint32_t v___x_5833_;
v___x_5833_ = lean_uint32_sub(v_curDebt_5804_, v_grow_5831_);
v___y_5809_ = v___y_5826_;
v___y_5810_ = v___x_5833_;
goto v___jp_5808_;
}
else
{
uint32_t v___x_5834_;
v___x_5834_ = 0;
v___y_5809_ = v___y_5826_;
v___y_5810_ = v___x_5834_;
goto v___jp_5808_;
}
}
}
v___jp_5835_:
{
if (v___y_5836_ == 0)
{
uint32_t v___x_5839_;
v___x_5839_ = 513;
v___y_5809_ = v___x_5839_;
v___y_5810_ = v_curDebt_5804_;
goto v___jp_5808_;
}
else
{
if (v___y_5837_ == 0)
{
uint32_t v___x_5840_;
v___x_5840_ = 514;
v___y_5809_ = v___x_5840_;
v___y_5810_ = v_curDebt_5804_;
goto v___jp_5808_;
}
else
{
if (v___y_5838_ == 0)
{
uint32_t v___x_5841_;
v___x_5841_ = 515;
v___y_5809_ = v___x_5841_;
v___y_5810_ = v_curDebt_5804_;
goto v___jp_5808_;
}
else
{
uint8_t v___x_5842_;
v___x_5842_ = lean_uint32_dec_lt(v_curCap_5803_, v_targetCap_5806_);
if (v___x_5842_ == 0)
{
uint8_t v___x_5843_;
v___x_5843_ = lean_uint32_dec_lt(v_targetCap_5806_, v_curCap_5803_);
if (v___x_5843_ == 0)
{
uint32_t v___x_5844_;
v___x_5844_ = 259;
v___y_5826_ = v___x_5844_;
goto v___jp_5825_;
}
else
{
uint32_t v___x_5845_;
v___x_5845_ = 1282;
v___y_5826_ = v___x_5845_;
goto v___jp_5825_;
}
}
else
{
uint32_t v___x_5846_;
v___x_5846_ = 1281;
v___y_5826_ = v___x_5846_;
goto v___jp_5825_;
}
}
}
}
}
v___jp_5848_:
{
uint8_t v_staticOk_5850_; uint32_t v___x_5851_; uint8_t v___x_5852_;
v_staticOk_5850_ = lean_uint8_dec_eq(v_isStaticNode_5802_, v___x_5847_);
v___x_5851_ = 1;
v___x_5852_ = lean_uint32_dec_le(v___x_5851_, v_targetCap_5806_);
if (v___x_5852_ == 0)
{
v___y_5836_ = v___y_5849_;
v___y_5837_ = v_staticOk_5850_;
v___y_5838_ = v___x_5852_;
goto v___jp_5835_;
}
else
{
uint8_t v___x_5853_;
v___x_5853_ = lean_uint32_dec_le(v_targetCap_5806_, v_maxCap_5807_);
v___y_5836_ = v___y_5849_;
v___y_5837_ = v_staticOk_5850_;
v___y_5838_ = v___x_5853_;
goto v___jp_5835_;
}
}
}
}

LEAN_EXPORT uint32_t orb_node_lane_step(uint8_t v_isSideQuestion_5875_, uint8_t v_isCoordinatorPriority_5876_, uint8_t v_hasWorkspaceBg_5877_, uint8_t v_isChildWorker_5878_, uint8_t v_isLongRunning_5879_, uint32_t v_mainRunning_5880_, uint32_t v_mainMax_5881_, uint32_t v_sideRunning_5882_, uint32_t v_sideMax_5883_, uint32_t v_coordRunning_5884_, uint32_t v_coordMax_5885_){
_start:
{
uint8_t v___x_5890_; uint8_t v___x_5891_;
v___x_5890_ = 1;
v___x_5891_ = lean_uint8_dec_eq(v_isSideQuestion_5875_, v___x_5890_);
if (v___x_5891_ == 0)
{
uint8_t v___x_5892_;
v___x_5892_ = lean_uint8_dec_eq(v_hasWorkspaceBg_5877_, v___x_5890_);
if (v___x_5892_ == 0)
{
uint8_t v___x_5893_;
v___x_5893_ = lean_uint8_dec_eq(v_isCoordinatorPriority_5876_, v___x_5890_);
if (v___x_5893_ == 0)
{
goto v___jp_5886_;
}
else
{
uint8_t v___x_5894_;
v___x_5894_ = lean_uint8_dec_eq(v_isChildWorker_5878_, v___x_5890_);
if (v___x_5894_ == 0)
{
uint8_t v___x_5895_;
v___x_5895_ = lean_uint8_dec_eq(v_isLongRunning_5879_, v___x_5890_);
if (v___x_5895_ == 0)
{
uint8_t v___x_5896_;
v___x_5896_ = lean_uint32_dec_lt(v_mainRunning_5880_, v_mainMax_5881_);
if (v___x_5896_ == 0)
{
uint8_t v___x_5897_;
v___x_5897_ = lean_uint32_dec_lt(v_coordRunning_5884_, v_coordMax_5885_);
if (v___x_5897_ == 0)
{
uint32_t v___x_5898_;
v___x_5898_ = 515;
return v___x_5898_;
}
else
{
uint32_t v___x_5899_;
v___x_5899_ = 259;
return v___x_5899_;
}
}
else
{
uint32_t v___x_5900_;
v___x_5900_ = 257;
return v___x_5900_;
}
}
else
{
goto v___jp_5886_;
}
}
else
{
goto v___jp_5886_;
}
}
}
else
{
uint8_t v___x_5901_;
v___x_5901_ = lean_uint32_dec_lt(v_coordRunning_5884_, v_coordMax_5885_);
if (v___x_5901_ == 0)
{
uint8_t v___x_5902_;
v___x_5902_ = lean_uint32_dec_lt(v_mainRunning_5880_, v_mainMax_5881_);
if (v___x_5902_ == 0)
{
uint32_t v___x_5903_;
v___x_5903_ = 515;
return v___x_5903_;
}
else
{
uint32_t v___x_5904_;
v___x_5904_ = 257;
return v___x_5904_;
}
}
else
{
uint32_t v___x_5905_;
v___x_5905_ = 260;
return v___x_5905_;
}
}
}
else
{
uint8_t v___x_5906_;
v___x_5906_ = lean_uint32_dec_lt(v_sideRunning_5882_, v_sideMax_5883_);
if (v___x_5906_ == 0)
{
uint32_t v___x_5907_;
v___x_5907_ = 514;
return v___x_5907_;
}
else
{
uint32_t v___x_5908_;
v___x_5908_ = 258;
return v___x_5908_;
}
}
v___jp_5886_:
{
uint8_t v___x_5887_;
v___x_5887_ = lean_uint32_dec_lt(v_mainRunning_5880_, v_mainMax_5881_);
if (v___x_5887_ == 0)
{
uint32_t v___x_5888_;
v___x_5888_ = 513;
return v___x_5888_;
}
else
{
uint32_t v___x_5889_;
v___x_5889_ = 257;
return v___x_5889_;
}
}
}
}

LEAN_EXPORT uint8_t orb_wire_verify_slice_io(uint64_t v_inPtr_5961_, uint64_t v_inLen_5962_, uint64_t v_outPtr_5963_, uint64_t v_outCap_5964_, uint64_t v_writtenLen_5965_, uint8_t v_is32Bit_5966_){
_start:
{
uint8_t v___x_5977_; uint8_t v___x_5978_;
v___x_5977_ = 1;
v___x_5978_ = lean_uint8_dec_le(v_is32Bit_5966_, v___x_5977_);
if (v___x_5978_ == 0)
{
uint8_t v___x_5979_;
v___x_5979_ = 6;
return v___x_5979_;
}
else
{
uint64_t v___x_5980_; uint8_t v___x_5981_; uint8_t v___y_5988_; uint8_t v___y_5991_; uint8_t v___y_6010_; uint8_t v___y_6027_;
v___x_5980_ = 0ULL;
v___x_5981_ = lean_uint64_dec_eq(v_inLen_5962_, v___x_5980_);
if (v___x_5981_ == 0)
{
uint8_t v___x_6031_;
v___x_6031_ = lean_uint64_dec_eq(v_inPtr_5961_, v___x_5980_);
if (v___x_6031_ == 0)
{
v___y_6027_ = v___x_5978_;
goto v___jp_6026_;
}
else
{
uint8_t v___x_6032_;
v___x_6032_ = 7;
return v___x_6032_;
}
}
else
{
v___y_6027_ = v___x_5978_;
goto v___jp_6026_;
}
v___jp_5982_:
{
if (v___x_5981_ == 0)
{
uint8_t v___x_5983_;
v___x_5983_ = lean_uint64_dec_eq(v_outCap_5964_, v___x_5980_);
if (v___x_5983_ == 0)
{
uint8_t v___x_5984_;
v___x_5984_ = lean_uint64_dec_le(v_inLen_5962_, v_outPtr_5963_);
if (v___x_5984_ == 0)
{
goto v___jp_5971_;
}
else
{
uint64_t v___x_5985_; uint8_t v___x_5986_;
v___x_5985_ = lean_uint64_sub(v_outPtr_5963_, v_inLen_5962_);
v___x_5986_ = lean_uint64_dec_le(v_inPtr_5961_, v___x_5985_);
if (v___x_5986_ == 0)
{
goto v___jp_5971_;
}
else
{
goto v___jp_5967_;
}
}
}
else
{
goto v___jp_5967_;
}
}
else
{
goto v___jp_5967_;
}
}
v___jp_5987_:
{
if (v___y_5988_ == 0)
{
uint8_t v___x_5989_;
v___x_5989_ = 8;
return v___x_5989_;
}
else
{
goto v___jp_5982_;
}
}
v___jp_5990_:
{
if (v___y_5991_ == 0)
{
uint8_t v___x_5992_;
v___x_5992_ = 8;
return v___x_5992_;
}
else
{
uint8_t v___x_5993_;
v___x_5993_ = lean_uint8_dec_eq(v_is32Bit_5966_, v___x_5977_);
if (v___x_5993_ == 0)
{
uint8_t v___x_5994_;
v___x_5994_ = lean_uint64_dec_eq(v_outPtr_5963_, v___x_5980_);
if (v___x_5994_ == 0)
{
uint8_t v___x_5995_;
v___x_5995_ = lean_uint64_dec_eq(v_outCap_5964_, v___x_5980_);
if (v___x_5995_ == 0)
{
uint64_t v___x_5996_; uint64_t v___x_5997_; uint64_t v___x_5998_; uint64_t v___x_5999_; uint8_t v___x_6000_;
v___x_5996_ = 1ULL;
v___x_5997_ = lean_uint64_sub(v_outPtr_5963_, v___x_5996_);
v___x_5998_ = 18446744073709551615ULL;
v___x_5999_ = lean_uint64_sub(v___x_5998_, v_outCap_5964_);
v___x_6000_ = lean_uint64_dec_le(v___x_5997_, v___x_5999_);
v___y_5988_ = v___x_6000_;
goto v___jp_5987_;
}
else
{
goto v___jp_5982_;
}
}
else
{
goto v___jp_5982_;
}
}
else
{
uint64_t v___x_6001_; uint8_t v___x_6002_;
v___x_6001_ = 4294967295ULL;
v___x_6002_ = lean_uint64_dec_le(v_outPtr_5963_, v___x_6001_);
if (v___x_6002_ == 0)
{
uint8_t v___x_6003_;
v___x_6003_ = 8;
return v___x_6003_;
}
else
{
uint8_t v___x_6004_;
v___x_6004_ = lean_uint64_dec_le(v_outCap_5964_, v___x_6001_);
if (v___x_6004_ == 0)
{
uint8_t v___x_6005_;
v___x_6005_ = 8;
return v___x_6005_;
}
else
{
uint64_t v___x_6006_; uint64_t v___x_6007_; uint8_t v___x_6008_;
v___x_6006_ = lean_uint64_add(v_outPtr_5963_, v_outCap_5964_);
v___x_6007_ = 4294967296ULL;
v___x_6008_ = lean_uint64_dec_le(v___x_6006_, v___x_6007_);
v___y_5988_ = v___x_6008_;
goto v___jp_5987_;
}
}
}
}
}
v___jp_6009_:
{
uint8_t v___x_6011_;
v___x_6011_ = lean_uint8_dec_eq(v_is32Bit_5966_, v___x_5977_);
if (v___x_6011_ == 0)
{
uint8_t v___x_6012_;
v___x_6012_ = lean_uint64_dec_eq(v_inPtr_5961_, v___x_5980_);
if (v___x_6012_ == 0)
{
if (v___x_5981_ == 0)
{
uint64_t v___x_6013_; uint64_t v___x_6014_; uint64_t v___x_6015_; uint64_t v___x_6016_; uint8_t v___x_6017_;
v___x_6013_ = 1ULL;
v___x_6014_ = lean_uint64_sub(v_inPtr_5961_, v___x_6013_);
v___x_6015_ = 18446744073709551615ULL;
v___x_6016_ = lean_uint64_sub(v___x_6015_, v_inLen_5962_);
v___x_6017_ = lean_uint64_dec_le(v___x_6014_, v___x_6016_);
v___y_5991_ = v___x_6017_;
goto v___jp_5990_;
}
else
{
v___y_5991_ = v___y_6010_;
goto v___jp_5990_;
}
}
else
{
v___y_5991_ = v___y_6010_;
goto v___jp_5990_;
}
}
else
{
uint64_t v___x_6018_; uint8_t v___x_6019_;
v___x_6018_ = 4294967295ULL;
v___x_6019_ = lean_uint64_dec_le(v_inPtr_5961_, v___x_6018_);
if (v___x_6019_ == 0)
{
uint8_t v___x_6020_;
v___x_6020_ = 8;
return v___x_6020_;
}
else
{
uint8_t v___x_6021_;
v___x_6021_ = lean_uint64_dec_le(v_inLen_5962_, v___x_6018_);
if (v___x_6021_ == 0)
{
uint8_t v___x_6022_;
v___x_6022_ = 8;
return v___x_6022_;
}
else
{
uint64_t v___x_6023_; uint64_t v___x_6024_; uint8_t v___x_6025_;
v___x_6023_ = lean_uint64_add(v_inPtr_5961_, v_inLen_5962_);
v___x_6024_ = 4294967296ULL;
v___x_6025_ = lean_uint64_dec_le(v___x_6023_, v___x_6024_);
v___y_5991_ = v___x_6025_;
goto v___jp_5990_;
}
}
}
}
v___jp_6026_:
{
uint8_t v___x_6028_;
v___x_6028_ = lean_uint64_dec_eq(v_outCap_5964_, v___x_5980_);
if (v___x_6028_ == 0)
{
uint8_t v___x_6029_;
v___x_6029_ = lean_uint64_dec_eq(v_outPtr_5963_, v___x_5980_);
if (v___x_6029_ == 0)
{
v___y_6010_ = v___y_6027_;
goto v___jp_6009_;
}
else
{
uint8_t v___x_6030_;
v___x_6030_ = 7;
return v___x_6030_;
}
}
else
{
v___y_6010_ = v___x_5978_;
goto v___jp_6009_;
}
}
}
v___jp_5967_:
{
uint8_t v___x_5968_;
v___x_5968_ = lean_uint64_dec_le(v_writtenLen_5965_, v_outCap_5964_);
if (v___x_5968_ == 0)
{
uint8_t v___x_5969_;
v___x_5969_ = 5;
return v___x_5969_;
}
else
{
uint8_t v___x_5970_;
v___x_5970_ = 0;
return v___x_5970_;
}
}
v___jp_5971_:
{
uint8_t v___x_5972_;
v___x_5972_ = lean_uint64_dec_le(v_outCap_5964_, v_inPtr_5961_);
if (v___x_5972_ == 0)
{
uint8_t v___x_5973_;
v___x_5973_ = 9;
return v___x_5973_;
}
else
{
uint64_t v___x_5974_; uint8_t v___x_5975_;
v___x_5974_ = lean_uint64_sub(v_inPtr_5961_, v_outCap_5964_);
v___x_5975_ = lean_uint64_dec_le(v_outPtr_5963_, v___x_5974_);
if (v___x_5975_ == 0)
{
uint8_t v___x_5976_;
v___x_5976_ = 9;
return v___x_5976_;
}
else
{
goto v___jp_5967_;
}
}
}
}
}

LEAN_EXPORT uint8_t orb_wire_encode_slice_step(uint64_t v_inArenaPtr_6047_, uint64_t v_outPtr_6048_, uint64_t v_outCap_6049_, uint32_t v_schemaId_6050_, uint32_t v_recordsCount_6051_, uint32_t v_arenaLen_6052_, uint32_t v_maxBudgetBytes_6053_, uint8_t v_is32Bit_6054_){
_start:
{
uint32_t v___x_6055_; uint8_t v___x_6056_;
v___x_6055_ = 1;
v___x_6056_ = lean_uint32_dec_le(v___x_6055_, v_schemaId_6050_);
if (v___x_6056_ == 0)
{
uint8_t v___x_6057_;
v___x_6057_ = 2;
return v___x_6057_;
}
else
{
uint32_t v___x_6058_; uint8_t v___x_6059_;
v___x_6058_ = 65535;
v___x_6059_ = lean_uint32_dec_le(v_schemaId_6050_, v___x_6058_);
if (v___x_6059_ == 0)
{
uint8_t v___x_6060_;
v___x_6060_ = 2;
return v___x_6060_;
}
else
{
uint32_t v___x_6061_; uint8_t v___x_6062_;
v___x_6061_ = 8191;
v___x_6062_ = lean_uint32_dec_le(v_recordsCount_6051_, v___x_6061_);
if (v___x_6062_ == 0)
{
uint8_t v___x_6063_;
v___x_6063_ = 3;
return v___x_6063_;
}
else
{
uint8_t v___x_6064_;
v___x_6064_ = lean_uint32_dec_le(v_arenaLen_6052_, v___x_6058_);
if (v___x_6064_ == 0)
{
uint8_t v___x_6065_;
v___x_6065_ = 3;
return v___x_6065_;
}
else
{
uint32_t v___x_6066_; uint32_t v_recordsBytes_6067_; uint32_t v_payloadLen_6068_; uint32_t v___x_6069_; uint32_t v_totalLen_6070_; uint8_t v___x_6071_;
v___x_6066_ = 3;
v_recordsBytes_6067_ = lean_uint32_shift_left(v_recordsCount_6051_, v___x_6066_);
v_payloadLen_6068_ = lean_uint32_add(v_recordsBytes_6067_, v_arenaLen_6052_);
v___x_6069_ = 24;
v_totalLen_6070_ = lean_uint32_add(v___x_6069_, v_payloadLen_6068_);
v___x_6071_ = lean_uint32_dec_le(v_totalLen_6070_, v_maxBudgetBytes_6053_);
if (v___x_6071_ == 0)
{
uint8_t v___x_6072_;
v___x_6072_ = 4;
return v___x_6072_;
}
else
{
uint8_t v___x_6073_; uint8_t v___x_6074_;
v___x_6073_ = 1;
v___x_6074_ = lean_uint8_dec_le(v_is32Bit_6054_, v___x_6073_);
if (v___x_6074_ == 0)
{
uint8_t v___x_6075_;
v___x_6075_ = 6;
return v___x_6075_;
}
else
{
uint64_t v___x_6076_; uint64_t v___x_6077_; uint64_t v___x_6088_; uint8_t v___x_6089_; uint8_t v___y_6096_; uint8_t v___y_6099_; uint8_t v___y_6118_; uint8_t v___y_6135_;
v___x_6076_ = lean_uint32_to_uint64(v_arenaLen_6052_);
v___x_6077_ = lean_uint32_to_uint64(v_totalLen_6070_);
v___x_6088_ = 0ULL;
v___x_6089_ = lean_uint64_dec_eq(v___x_6076_, v___x_6088_);
if (v___x_6089_ == 0)
{
uint8_t v___x_6139_;
v___x_6139_ = lean_uint64_dec_eq(v_inArenaPtr_6047_, v___x_6088_);
if (v___x_6139_ == 0)
{
v___y_6135_ = v___x_6074_;
goto v___jp_6134_;
}
else
{
uint8_t v___x_6140_;
v___x_6140_ = 7;
return v___x_6140_;
}
}
else
{
v___y_6135_ = v___x_6074_;
goto v___jp_6134_;
}
v___jp_6078_:
{
uint8_t v___x_6079_;
v___x_6079_ = lean_uint64_dec_le(v___x_6077_, v_outCap_6049_);
if (v___x_6079_ == 0)
{
uint8_t v___x_6080_;
v___x_6080_ = 5;
return v___x_6080_;
}
else
{
uint8_t v___x_6081_;
v___x_6081_ = 0;
return v___x_6081_;
}
}
v___jp_6082_:
{
uint8_t v___x_6083_;
v___x_6083_ = lean_uint64_dec_le(v_outCap_6049_, v_inArenaPtr_6047_);
if (v___x_6083_ == 0)
{
uint8_t v___x_6084_;
v___x_6084_ = 9;
return v___x_6084_;
}
else
{
uint64_t v___x_6085_; uint8_t v___x_6086_;
v___x_6085_ = lean_uint64_sub(v_inArenaPtr_6047_, v_outCap_6049_);
v___x_6086_ = lean_uint64_dec_le(v_outPtr_6048_, v___x_6085_);
if (v___x_6086_ == 0)
{
uint8_t v___x_6087_;
v___x_6087_ = 9;
return v___x_6087_;
}
else
{
goto v___jp_6078_;
}
}
}
v___jp_6090_:
{
if (v___x_6089_ == 0)
{
uint8_t v___x_6091_;
v___x_6091_ = lean_uint64_dec_eq(v_outCap_6049_, v___x_6088_);
if (v___x_6091_ == 0)
{
uint8_t v___x_6092_;
v___x_6092_ = lean_uint64_dec_le(v___x_6076_, v_outPtr_6048_);
if (v___x_6092_ == 0)
{
goto v___jp_6082_;
}
else
{
uint64_t v___x_6093_; uint8_t v___x_6094_;
v___x_6093_ = lean_uint64_sub(v_outPtr_6048_, v___x_6076_);
v___x_6094_ = lean_uint64_dec_le(v_inArenaPtr_6047_, v___x_6093_);
if (v___x_6094_ == 0)
{
goto v___jp_6082_;
}
else
{
goto v___jp_6078_;
}
}
}
else
{
goto v___jp_6078_;
}
}
else
{
goto v___jp_6078_;
}
}
v___jp_6095_:
{
if (v___y_6096_ == 0)
{
uint8_t v___x_6097_;
v___x_6097_ = 8;
return v___x_6097_;
}
else
{
goto v___jp_6090_;
}
}
v___jp_6098_:
{
if (v___y_6099_ == 0)
{
uint8_t v___x_6100_;
v___x_6100_ = 8;
return v___x_6100_;
}
else
{
uint8_t v___x_6101_;
v___x_6101_ = lean_uint8_dec_eq(v_is32Bit_6054_, v___x_6073_);
if (v___x_6101_ == 0)
{
uint8_t v___x_6102_;
v___x_6102_ = lean_uint64_dec_eq(v_outPtr_6048_, v___x_6088_);
if (v___x_6102_ == 0)
{
uint8_t v___x_6103_;
v___x_6103_ = lean_uint64_dec_eq(v_outCap_6049_, v___x_6088_);
if (v___x_6103_ == 0)
{
uint64_t v___x_6104_; uint64_t v___x_6105_; uint64_t v___x_6106_; uint64_t v___x_6107_; uint8_t v___x_6108_;
v___x_6104_ = 1ULL;
v___x_6105_ = lean_uint64_sub(v_outPtr_6048_, v___x_6104_);
v___x_6106_ = 18446744073709551615ULL;
v___x_6107_ = lean_uint64_sub(v___x_6106_, v_outCap_6049_);
v___x_6108_ = lean_uint64_dec_le(v___x_6105_, v___x_6107_);
v___y_6096_ = v___x_6108_;
goto v___jp_6095_;
}
else
{
goto v___jp_6090_;
}
}
else
{
goto v___jp_6090_;
}
}
else
{
uint64_t v___x_6109_; uint8_t v___x_6110_;
v___x_6109_ = 4294967295ULL;
v___x_6110_ = lean_uint64_dec_le(v_outPtr_6048_, v___x_6109_);
if (v___x_6110_ == 0)
{
uint8_t v___x_6111_;
v___x_6111_ = 8;
return v___x_6111_;
}
else
{
uint8_t v___x_6112_;
v___x_6112_ = lean_uint64_dec_le(v_outCap_6049_, v___x_6109_);
if (v___x_6112_ == 0)
{
uint8_t v___x_6113_;
v___x_6113_ = 8;
return v___x_6113_;
}
else
{
uint64_t v___x_6114_; uint64_t v___x_6115_; uint8_t v___x_6116_;
v___x_6114_ = lean_uint64_add(v_outPtr_6048_, v_outCap_6049_);
v___x_6115_ = 4294967296ULL;
v___x_6116_ = lean_uint64_dec_le(v___x_6114_, v___x_6115_);
v___y_6096_ = v___x_6116_;
goto v___jp_6095_;
}
}
}
}
}
v___jp_6117_:
{
uint8_t v___x_6119_;
v___x_6119_ = lean_uint8_dec_eq(v_is32Bit_6054_, v___x_6073_);
if (v___x_6119_ == 0)
{
uint8_t v___x_6120_;
v___x_6120_ = lean_uint64_dec_eq(v_inArenaPtr_6047_, v___x_6088_);
if (v___x_6120_ == 0)
{
if (v___x_6089_ == 0)
{
uint64_t v___x_6121_; uint64_t v___x_6122_; uint64_t v___x_6123_; uint64_t v___x_6124_; uint8_t v___x_6125_;
v___x_6121_ = 1ULL;
v___x_6122_ = lean_uint64_sub(v_inArenaPtr_6047_, v___x_6121_);
v___x_6123_ = 18446744073709551615ULL;
v___x_6124_ = lean_uint64_sub(v___x_6123_, v___x_6076_);
v___x_6125_ = lean_uint64_dec_le(v___x_6122_, v___x_6124_);
v___y_6099_ = v___x_6125_;
goto v___jp_6098_;
}
else
{
v___y_6099_ = v___y_6118_;
goto v___jp_6098_;
}
}
else
{
v___y_6099_ = v___y_6118_;
goto v___jp_6098_;
}
}
else
{
uint64_t v___x_6126_; uint8_t v___x_6127_;
v___x_6126_ = 4294967295ULL;
v___x_6127_ = lean_uint64_dec_le(v_inArenaPtr_6047_, v___x_6126_);
if (v___x_6127_ == 0)
{
uint8_t v___x_6128_;
v___x_6128_ = 8;
return v___x_6128_;
}
else
{
uint8_t v___x_6129_;
v___x_6129_ = lean_uint64_dec_le(v___x_6076_, v___x_6126_);
if (v___x_6129_ == 0)
{
uint8_t v___x_6130_;
v___x_6130_ = 8;
return v___x_6130_;
}
else
{
uint64_t v___x_6131_; uint64_t v___x_6132_; uint8_t v___x_6133_;
v___x_6131_ = lean_uint64_add(v_inArenaPtr_6047_, v___x_6076_);
v___x_6132_ = 4294967296ULL;
v___x_6133_ = lean_uint64_dec_le(v___x_6131_, v___x_6132_);
v___y_6099_ = v___x_6133_;
goto v___jp_6098_;
}
}
}
}
v___jp_6134_:
{
uint8_t v___x_6136_;
v___x_6136_ = lean_uint64_dec_eq(v_outCap_6049_, v___x_6088_);
if (v___x_6136_ == 0)
{
uint8_t v___x_6137_;
v___x_6137_ = lean_uint64_dec_eq(v_outPtr_6048_, v___x_6088_);
if (v___x_6137_ == 0)
{
v___y_6118_ = v___y_6135_;
goto v___jp_6117_;
}
else
{
uint8_t v___x_6138_;
v___x_6138_ = 7;
return v___x_6138_;
}
}
else
{
v___y_6118_ = v___x_6074_;
goto v___jp_6117_;
}
}
}
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_wire_decode_slice_step(uint64_t v_inPtr_6159_, uint64_t v_inLen_6160_, uint8_t v_is32Bit_6161_, uint32_t v_magic_6162_, uint32_t v_abiVersion_6163_, uint32_t v_schemaId_6164_, uint32_t v_expectedSchemaId_6165_, uint32_t v_totalLen_6166_, uint32_t v_payloadLen_6167_, uint32_t v_arenaOff_6168_, uint32_t v_arenaLen_6169_, uint32_t v_maxBudgetBytes_6170_){
_start:
{
uint32_t v___y_6172_; uint8_t v___y_6173_; uint8_t v___y_6174_; uint8_t v___y_6196_; uint8_t v___y_6224_; uint8_t v___x_6226_; uint8_t v___x_6227_;
v___x_6226_ = 1;
v___x_6227_ = lean_uint8_dec_le(v_is32Bit_6161_, v___x_6226_);
if (v___x_6227_ == 0)
{
uint8_t v___x_6228_;
v___x_6228_ = 6;
v___y_6196_ = v___x_6228_;
goto v___jp_6195_;
}
else
{
uint64_t v___x_6229_; uint8_t v___x_6230_;
v___x_6229_ = 0ULL;
v___x_6230_ = lean_uint64_dec_eq(v_inLen_6160_, v___x_6229_);
if (v___x_6230_ == 0)
{
uint8_t v___x_6247_;
v___x_6247_ = lean_uint64_dec_eq(v_inPtr_6159_, v___x_6229_);
if (v___x_6247_ == 0)
{
goto v___jp_6231_;
}
else
{
uint8_t v___x_6248_;
v___x_6248_ = 7;
v___y_6196_ = v___x_6248_;
goto v___jp_6195_;
}
}
else
{
goto v___jp_6231_;
}
v___jp_6231_:
{
uint8_t v___x_6232_;
v___x_6232_ = lean_uint8_dec_eq(v_is32Bit_6161_, v___x_6226_);
if (v___x_6232_ == 0)
{
uint8_t v___x_6233_;
v___x_6233_ = lean_uint64_dec_eq(v_inPtr_6159_, v___x_6229_);
if (v___x_6233_ == 0)
{
if (v___x_6230_ == 0)
{
uint64_t v___x_6234_; uint64_t v___x_6235_; uint64_t v___x_6236_; uint64_t v___x_6237_; uint8_t v___x_6238_;
v___x_6234_ = 1ULL;
v___x_6235_ = lean_uint64_sub(v_inPtr_6159_, v___x_6234_);
v___x_6236_ = 18446744073709551615ULL;
v___x_6237_ = lean_uint64_sub(v___x_6236_, v_inLen_6160_);
v___x_6238_ = lean_uint64_dec_le(v___x_6235_, v___x_6237_);
v___y_6224_ = v___x_6238_;
goto v___jp_6223_;
}
else
{
goto v___jp_6221_;
}
}
else
{
goto v___jp_6221_;
}
}
else
{
uint64_t v___x_6239_; uint8_t v___x_6240_;
v___x_6239_ = 4294967295ULL;
v___x_6240_ = lean_uint64_dec_le(v_inPtr_6159_, v___x_6239_);
if (v___x_6240_ == 0)
{
uint8_t v___x_6241_;
v___x_6241_ = 8;
v___y_6196_ = v___x_6241_;
goto v___jp_6195_;
}
else
{
uint8_t v___x_6242_;
v___x_6242_ = lean_uint64_dec_le(v_inLen_6160_, v___x_6239_);
if (v___x_6242_ == 0)
{
uint8_t v___x_6243_;
v___x_6243_ = 8;
v___y_6196_ = v___x_6243_;
goto v___jp_6195_;
}
else
{
uint64_t v___x_6244_; uint64_t v___x_6245_; uint8_t v___x_6246_;
v___x_6244_ = lean_uint64_add(v_inPtr_6159_, v_inLen_6160_);
v___x_6245_ = 4294967296ULL;
v___x_6246_ = lean_uint64_dec_le(v___x_6244_, v___x_6245_);
v___y_6224_ = v___x_6246_;
goto v___jp_6223_;
}
}
}
}
}
v___jp_6171_:
{
uint8_t v___x_6175_;
v___x_6175_ = lean_uint8_dec_eq(v___y_6174_, v___y_6173_);
if (v___x_6175_ == 0)
{
return v___y_6174_;
}
else
{
uint64_t v___x_6176_; uint8_t v___x_6177_;
v___x_6176_ = lean_uint32_to_uint64(v_totalLen_6166_);
v___x_6177_ = lean_uint64_dec_eq(v_inLen_6160_, v___x_6176_);
if (v___x_6177_ == 0)
{
uint8_t v___x_6178_;
v___x_6178_ = 3;
return v___x_6178_;
}
else
{
uint32_t v___x_6179_; uint32_t v___x_6180_; uint8_t v___x_6181_;
v___x_6179_ = 7;
v___x_6180_ = lean_uint32_land(v_arenaOff_6168_, v___x_6179_);
v___x_6181_ = lean_uint32_dec_eq(v___x_6180_, v___y_6172_);
if (v___x_6181_ == 0)
{
uint8_t v___x_6182_;
v___x_6182_ = 3;
return v___x_6182_;
}
else
{
uint32_t v___x_6183_; uint8_t v___x_6184_;
v___x_6183_ = 65535;
v___x_6184_ = lean_uint32_dec_le(v_arenaOff_6168_, v___x_6183_);
if (v___x_6184_ == 0)
{
uint8_t v___x_6185_;
v___x_6185_ = 3;
return v___x_6185_;
}
else
{
uint8_t v___x_6186_;
v___x_6186_ = lean_uint32_dec_le(v_arenaLen_6169_, v___x_6183_);
if (v___x_6186_ == 0)
{
uint8_t v___x_6187_;
v___x_6187_ = 3;
return v___x_6187_;
}
else
{
uint32_t v___x_6188_; uint8_t v___x_6189_;
v___x_6188_ = lean_uint32_add(v_arenaOff_6168_, v_arenaLen_6169_);
v___x_6189_ = lean_uint32_dec_eq(v___x_6188_, v_payloadLen_6167_);
if (v___x_6189_ == 0)
{
uint8_t v___x_6190_;
v___x_6190_ = 3;
return v___x_6190_;
}
else
{
uint32_t v___x_6191_; uint32_t v___x_6192_; uint8_t v___x_6193_;
v___x_6191_ = 24;
v___x_6192_ = lean_uint32_add(v___x_6191_, v_payloadLen_6167_);
v___x_6193_ = lean_uint32_dec_eq(v___x_6192_, v_totalLen_6166_);
if (v___x_6193_ == 0)
{
uint8_t v___x_6194_;
v___x_6194_ = 3;
return v___x_6194_;
}
else
{
return v___y_6173_;
}
}
}
}
}
}
}
}
v___jp_6195_:
{
uint8_t v___x_6197_; uint8_t v___x_6198_;
v___x_6197_ = 0;
v___x_6198_ = lean_uint8_dec_eq(v___y_6196_, v___x_6197_);
if (v___x_6198_ == 0)
{
return v___y_6196_;
}
else
{
uint32_t v___x_6199_; uint32_t v___x_6200_; uint8_t v___x_6201_;
v___x_6199_ = 0;
v___x_6200_ = 1330790999;
v___x_6201_ = lean_uint32_dec_eq(v_magic_6162_, v___x_6200_);
if (v___x_6201_ == 0)
{
uint8_t v___x_6202_;
v___x_6202_ = 1;
v___y_6172_ = v___x_6199_;
v___y_6173_ = v___x_6197_;
v___y_6174_ = v___x_6202_;
goto v___jp_6171_;
}
else
{
uint32_t v___x_6203_; uint8_t v___x_6204_;
v___x_6203_ = 1;
v___x_6204_ = lean_uint32_dec_eq(v_abiVersion_6163_, v___x_6203_);
if (v___x_6204_ == 0)
{
uint8_t v___x_6205_;
v___x_6205_ = 1;
v___y_6172_ = v___x_6199_;
v___y_6173_ = v___x_6197_;
v___y_6174_ = v___x_6205_;
goto v___jp_6171_;
}
else
{
uint8_t v___x_6206_;
v___x_6206_ = lean_uint32_dec_eq(v_schemaId_6164_, v_expectedSchemaId_6165_);
if (v___x_6206_ == 0)
{
uint8_t v___x_6207_;
v___x_6207_ = 2;
v___y_6172_ = v___x_6199_;
v___y_6173_ = v___x_6197_;
v___y_6174_ = v___x_6207_;
goto v___jp_6171_;
}
else
{
uint32_t v___x_6208_; uint8_t v___x_6209_;
v___x_6208_ = 24;
v___x_6209_ = lean_uint32_dec_le(v___x_6208_, v_totalLen_6166_);
if (v___x_6209_ == 0)
{
uint8_t v___x_6210_;
v___x_6210_ = 3;
v___y_6172_ = v___x_6199_;
v___y_6173_ = v___x_6197_;
v___y_6174_ = v___x_6210_;
goto v___jp_6171_;
}
else
{
uint8_t v___x_6211_;
v___x_6211_ = lean_uint32_dec_le(v_totalLen_6166_, v_maxBudgetBytes_6170_);
if (v___x_6211_ == 0)
{
uint8_t v___x_6212_;
v___x_6212_ = 4;
v___y_6172_ = v___x_6199_;
v___y_6173_ = v___x_6197_;
v___y_6174_ = v___x_6212_;
goto v___jp_6171_;
}
else
{
uint32_t v___x_6213_; uint8_t v___x_6214_;
v___x_6213_ = lean_uint32_sub(v_totalLen_6166_, v___x_6208_);
v___x_6214_ = lean_uint32_dec_le(v_payloadLen_6167_, v___x_6213_);
if (v___x_6214_ == 0)
{
uint8_t v___x_6215_;
v___x_6215_ = 3;
v___y_6172_ = v___x_6199_;
v___y_6173_ = v___x_6197_;
v___y_6174_ = v___x_6215_;
goto v___jp_6171_;
}
else
{
uint8_t v___x_6216_;
v___x_6216_ = lean_uint32_dec_le(v_arenaOff_6168_, v_payloadLen_6167_);
if (v___x_6216_ == 0)
{
uint8_t v___x_6217_;
v___x_6217_ = 3;
v___y_6172_ = v___x_6199_;
v___y_6173_ = v___x_6197_;
v___y_6174_ = v___x_6217_;
goto v___jp_6171_;
}
else
{
uint32_t v___x_6218_; uint8_t v___x_6219_;
v___x_6218_ = lean_uint32_sub(v_payloadLen_6167_, v_arenaOff_6168_);
v___x_6219_ = lean_uint32_dec_le(v_arenaLen_6169_, v___x_6218_);
if (v___x_6219_ == 0)
{
uint8_t v___x_6220_;
v___x_6220_ = 3;
v___y_6172_ = v___x_6199_;
v___y_6173_ = v___x_6197_;
v___y_6174_ = v___x_6220_;
goto v___jp_6171_;
}
else
{
v___y_6172_ = v___x_6199_;
v___y_6173_ = v___x_6197_;
v___y_6174_ = v___x_6197_;
goto v___jp_6171_;
}
}
}
}
}
}
}
}
}
}
v___jp_6221_:
{
uint8_t v___x_6222_;
v___x_6222_ = 0;
v___y_6196_ = v___x_6222_;
goto v___jp_6195_;
}
v___jp_6223_:
{
if (v___y_6224_ == 0)
{
uint8_t v___x_6225_;
v___x_6225_ = 8;
v___y_6196_ = v___x_6225_;
goto v___jp_6195_;
}
else
{
goto v___jp_6221_;
}
}
}
}

LEAN_EXPORT uint8_t orb_fleet_endpoint_gate(uint8_t v_meshReachable_6275_, uint8_t v_routerReady_6276_, uint8_t v_modelLoaded_6277_, uint8_t v_breakerOpen_6278_){
_start:
{
uint8_t v___x_6279_; uint8_t v___x_6280_;
v___x_6279_ = 1;
v___x_6280_ = lean_uint8_dec_eq(v_meshReachable_6275_, v___x_6279_);
if (v___x_6280_ == 0)
{
uint8_t v___x_6281_;
v___x_6281_ = 0;
return v___x_6281_;
}
else
{
uint8_t v___x_6282_;
v___x_6282_ = lean_uint8_dec_eq(v_routerReady_6276_, v___x_6279_);
if (v___x_6282_ == 0)
{
uint8_t v___x_6283_;
v___x_6283_ = 0;
return v___x_6283_;
}
else
{
uint8_t v___x_6284_;
v___x_6284_ = lean_uint8_dec_eq(v_modelLoaded_6277_, v___x_6279_);
if (v___x_6284_ == 0)
{
uint8_t v___x_6285_;
v___x_6285_ = 0;
return v___x_6285_;
}
else
{
uint8_t v___x_6286_; uint8_t v___x_6287_;
v___x_6286_ = 0;
v___x_6287_ = lean_uint8_dec_eq(v_breakerOpen_6278_, v___x_6286_);
if (v___x_6287_ == 0)
{
return v___x_6286_;
}
else
{
return v___x_6279_;
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_prefill_deadline_ms(uint64_t v_promptTokens_6298_, uint64_t v_baseMs_6299_, uint64_t v_perKTokensMs_6300_, uint64_t v_maxPrefillMs_6301_){
_start:
{
uint8_t v___x_6302_;
v___x_6302_ = lean_uint64_dec_le(v_maxPrefillMs_6301_, v_baseMs_6299_);
if (v___x_6302_ == 0)
{
uint64_t v___x_6303_; uint8_t v___x_6304_;
v___x_6303_ = 0ULL;
v___x_6304_ = lean_uint64_dec_eq(v_perKTokensMs_6300_, v___x_6303_);
if (v___x_6304_ == 0)
{
uint64_t v___x_6305_; uint64_t v___x_6306_; uint8_t v___x_6307_;
v___x_6305_ = 10ULL;
v___x_6306_ = lean_uint64_shift_right(v_promptTokens_6298_, v___x_6305_);
v___x_6307_ = lean_uint64_dec_eq(v___x_6306_, v___x_6303_);
if (v___x_6307_ == 0)
{
uint64_t v___x_6308_; uint64_t v___x_6309_; uint8_t v___x_6310_;
v___x_6308_ = lean_uint64_sub(v_maxPrefillMs_6301_, v_baseMs_6299_);
v___x_6309_ = lean_uint64_div(v___x_6308_, v_perKTokensMs_6300_);
v___x_6310_ = lean_uint64_dec_lt(v___x_6309_, v___x_6306_);
if (v___x_6310_ == 0)
{
uint64_t v___x_6311_; uint64_t v___x_6312_;
v___x_6311_ = lean_uint64_mul(v___x_6306_, v_perKTokensMs_6300_);
v___x_6312_ = lean_uint64_add(v_baseMs_6299_, v___x_6311_);
return v___x_6312_;
}
else
{
return v_maxPrefillMs_6301_;
}
}
else
{
return v_baseMs_6299_;
}
}
else
{
return v_baseMs_6299_;
}
}
else
{
return v_baseMs_6299_;
}
}
}

LEAN_EXPORT uint64_t orb_scroll_policy_gap(uint64_t v_height_6487_, uint64_t v_client_6488_, uint64_t v_top_6489_){
_start:
{
uint64_t v___y_6491_; uint64_t v_diff_6498_; uint64_t v___x_6499_; uint8_t v_aNeg_6500_; uint8_t v_bNeg_6501_; uint8_t v_dNeg_6502_; uint8_t v___y_6504_; uint8_t v___y_6506_;
v_diff_6498_ = lean_uint64_sub(v_height_6487_, v_top_6489_);
v___x_6499_ = 9223372036854775808ULL;
v_aNeg_6500_ = lean_uint64_dec_le(v___x_6499_, v_height_6487_);
v_bNeg_6501_ = lean_uint64_dec_le(v___x_6499_, v_top_6489_);
v_dNeg_6502_ = lean_uint64_dec_le(v___x_6499_, v_diff_6498_);
if (v_aNeg_6500_ == 0)
{
if (v_bNeg_6501_ == 0)
{
v___y_6506_ = v_bNeg_6501_;
goto v___jp_6505_;
}
else
{
if (v_dNeg_6502_ == 0)
{
v___y_6506_ = v_dNeg_6502_;
goto v___jp_6505_;
}
else
{
uint64_t v___x_6507_;
v___x_6507_ = 9223372036854775807ULL;
v___y_6491_ = v___x_6507_;
goto v___jp_6490_;
}
}
}
else
{
uint8_t v___x_6508_;
v___x_6508_ = 0;
v___y_6506_ = v___x_6508_;
goto v___jp_6505_;
}
v___jp_6490_:
{
uint64_t v_diff_6492_; uint64_t v___x_6493_; uint8_t v_aNeg_6494_; uint8_t v_bNeg_6495_; uint8_t v_dNeg_6496_;
v_diff_6492_ = lean_uint64_sub(v___y_6491_, v_client_6488_);
v___x_6493_ = 9223372036854775808ULL;
v_aNeg_6494_ = lean_uint64_dec_le(v___x_6493_, v___y_6491_);
v_bNeg_6495_ = lean_uint64_dec_le(v___x_6493_, v_client_6488_);
v_dNeg_6496_ = lean_uint64_dec_le(v___x_6493_, v_diff_6492_);
if (v_aNeg_6494_ == 0)
{
if (v_bNeg_6495_ == 0)
{
return v_diff_6492_;
}
else
{
if (v_dNeg_6496_ == 0)
{
return v_diff_6492_;
}
else
{
uint64_t v___x_6497_;
v___x_6497_ = 9223372036854775807ULL;
return v___x_6497_;
}
}
}
else
{
if (v_bNeg_6495_ == 0)
{
if (v_dNeg_6496_ == 0)
{
return v___x_6493_;
}
else
{
return v_diff_6492_;
}
}
else
{
return v_diff_6492_;
}
}
}
v___jp_6503_:
{
if (v_dNeg_6502_ == 0)
{
v___y_6491_ = v___x_6499_;
goto v___jp_6490_;
}
else
{
if (v___y_6504_ == 0)
{
v___y_6491_ = v_diff_6498_;
goto v___jp_6490_;
}
else
{
v___y_6491_ = v___x_6499_;
goto v___jp_6490_;
}
}
}
v___jp_6505_:
{
if (v_aNeg_6500_ == 0)
{
v___y_6491_ = v_diff_6498_;
goto v___jp_6490_;
}
else
{
if (v_bNeg_6501_ == 0)
{
v___y_6504_ = v___y_6506_;
goto v___jp_6503_;
}
else
{
if (v___y_6506_ == 0)
{
v___y_6491_ = v_diff_6498_;
goto v___jp_6490_;
}
else
{
v___y_6504_ = v___y_6506_;
goto v___jp_6503_;
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_scroll_policy_correct(uint64_t v_height_6517_, uint64_t v_client_6518_, uint64_t v_top_6519_, uint64_t v_anchorDoc_6520_, uint64_t v_y0_6521_){
_start:
{
uint64_t v___y_6523_; uint64_t v___y_6524_; uint64_t v___y_6529_; uint64_t v___y_6530_; uint64_t v___y_6531_; uint64_t v___y_6537_; uint64_t v___y_6538_; uint64_t v___y_6539_; uint64_t v___y_6544_; uint64_t v___y_6553_; uint64_t v___y_6561_; uint64_t v_diff_6568_; uint64_t v___x_6569_; uint8_t v_aNeg_6570_; uint8_t v_bNeg_6571_; uint8_t v_dNeg_6572_; uint8_t v___y_6574_; uint8_t v___y_6576_;
v_diff_6568_ = lean_uint64_sub(v_anchorDoc_6520_, v_top_6519_);
v___x_6569_ = 9223372036854775808ULL;
v_aNeg_6570_ = lean_uint64_dec_le(v___x_6569_, v_anchorDoc_6520_);
v_bNeg_6571_ = lean_uint64_dec_le(v___x_6569_, v_top_6519_);
v_dNeg_6572_ = lean_uint64_dec_le(v___x_6569_, v_diff_6568_);
if (v_aNeg_6570_ == 0)
{
if (v_bNeg_6571_ == 0)
{
v___y_6576_ = v_bNeg_6571_;
goto v___jp_6575_;
}
else
{
if (v_dNeg_6572_ == 0)
{
v___y_6576_ = v_dNeg_6572_;
goto v___jp_6575_;
}
else
{
uint64_t v___x_6577_;
v___x_6577_ = 9223372036854775807ULL;
v___y_6561_ = v___x_6577_;
goto v___jp_6560_;
}
}
}
else
{
uint8_t v___x_6578_;
v___x_6578_ = 0;
v___y_6576_ = v___x_6578_;
goto v___jp_6575_;
}
v___jp_6522_:
{
uint64_t v___x_6525_; uint64_t v___x_6526_; uint8_t v___x_6527_;
v___x_6525_ = 9223372036854775808ULL;
v___x_6526_ = lean_uint64_add(v___y_6524_, v___x_6525_);
v___x_6527_ = lean_uint64_dec_lt(v___x_6525_, v___x_6526_);
if (v___x_6527_ == 0)
{
return v___y_6523_;
}
else
{
return v___y_6524_;
}
}
v___jp_6528_:
{
uint64_t v___x_6532_; uint64_t v___x_6533_; uint64_t v___x_6534_; uint8_t v___x_6535_;
v___x_6532_ = 9223372036854775808ULL;
v___x_6533_ = lean_uint64_add(v___y_6530_, v___x_6532_);
v___x_6534_ = lean_uint64_add(v___y_6531_, v___x_6532_);
v___x_6535_ = lean_uint64_dec_le(v___x_6533_, v___x_6534_);
if (v___x_6535_ == 0)
{
v___y_6523_ = v___y_6529_;
v___y_6524_ = v___y_6531_;
goto v___jp_6522_;
}
else
{
v___y_6523_ = v___y_6529_;
v___y_6524_ = v___y_6530_;
goto v___jp_6522_;
}
}
v___jp_6536_:
{
uint64_t v___x_6540_; uint64_t v___x_6541_; uint8_t v___x_6542_;
v___x_6540_ = 9223372036854775808ULL;
v___x_6541_ = lean_uint64_add(v___y_6539_, v___x_6540_);
v___x_6542_ = lean_uint64_dec_lt(v___x_6540_, v___x_6541_);
if (v___x_6542_ == 0)
{
v___y_6529_ = v___y_6538_;
v___y_6530_ = v___y_6537_;
v___y_6531_ = v___y_6538_;
goto v___jp_6528_;
}
else
{
v___y_6529_ = v___y_6538_;
v___y_6530_ = v___y_6537_;
v___y_6531_ = v___y_6539_;
goto v___jp_6528_;
}
}
v___jp_6543_:
{
uint64_t v___x_6545_; uint64_t v_diff_6546_; uint64_t v___x_6547_; uint8_t v_aNeg_6548_; uint8_t v_bNeg_6549_; uint8_t v_dNeg_6550_;
v___x_6545_ = 0ULL;
v_diff_6546_ = lean_uint64_sub(v_height_6517_, v_client_6518_);
v___x_6547_ = 9223372036854775808ULL;
v_aNeg_6548_ = lean_uint64_dec_le(v___x_6547_, v_height_6517_);
v_bNeg_6549_ = lean_uint64_dec_le(v___x_6547_, v_client_6518_);
v_dNeg_6550_ = lean_uint64_dec_le(v___x_6547_, v_diff_6546_);
if (v_aNeg_6548_ == 0)
{
if (v_bNeg_6549_ == 0)
{
v___y_6537_ = v___y_6544_;
v___y_6538_ = v___x_6545_;
v___y_6539_ = v_diff_6546_;
goto v___jp_6536_;
}
else
{
if (v_dNeg_6550_ == 0)
{
v___y_6537_ = v___y_6544_;
v___y_6538_ = v___x_6545_;
v___y_6539_ = v_diff_6546_;
goto v___jp_6536_;
}
else
{
uint64_t v___x_6551_;
v___x_6551_ = 9223372036854775807ULL;
v___y_6537_ = v___y_6544_;
v___y_6538_ = v___x_6545_;
v___y_6539_ = v___x_6551_;
goto v___jp_6536_;
}
}
}
else
{
if (v_bNeg_6549_ == 0)
{
if (v_dNeg_6550_ == 0)
{
v___y_6537_ = v___y_6544_;
v___y_6538_ = v___x_6545_;
v___y_6539_ = v___x_6547_;
goto v___jp_6536_;
}
else
{
v___y_6537_ = v___y_6544_;
v___y_6538_ = v___x_6545_;
v___y_6539_ = v_diff_6546_;
goto v___jp_6536_;
}
}
else
{
v___y_6537_ = v___y_6544_;
v___y_6538_ = v___x_6545_;
v___y_6539_ = v_diff_6546_;
goto v___jp_6536_;
}
}
}
v___jp_6552_:
{
uint64_t v_sum_6554_; uint64_t v___x_6555_; uint8_t v_aNeg_6556_; uint8_t v_bNeg_6557_; uint8_t v_sNeg_6558_;
v_sum_6554_ = lean_uint64_add(v_top_6519_, v___y_6553_);
v___x_6555_ = 9223372036854775808ULL;
v_aNeg_6556_ = lean_uint64_dec_le(v___x_6555_, v_top_6519_);
v_bNeg_6557_ = lean_uint64_dec_le(v___x_6555_, v___y_6553_);
v_sNeg_6558_ = lean_uint64_dec_le(v___x_6555_, v_sum_6554_);
if (v_aNeg_6556_ == 0)
{
if (v_bNeg_6557_ == 0)
{
if (v_sNeg_6558_ == 0)
{
v___y_6544_ = v_sum_6554_;
goto v___jp_6543_;
}
else
{
uint64_t v___x_6559_;
v___x_6559_ = 9223372036854775807ULL;
v___y_6544_ = v___x_6559_;
goto v___jp_6543_;
}
}
else
{
v___y_6544_ = v_sum_6554_;
goto v___jp_6543_;
}
}
else
{
if (v_bNeg_6557_ == 0)
{
v___y_6544_ = v_sum_6554_;
goto v___jp_6543_;
}
else
{
if (v_sNeg_6558_ == 0)
{
v___y_6544_ = v___x_6555_;
goto v___jp_6543_;
}
else
{
v___y_6544_ = v_sum_6554_;
goto v___jp_6543_;
}
}
}
}
v___jp_6560_:
{
uint64_t v_diff_6562_; uint64_t v___x_6563_; uint8_t v_aNeg_6564_; uint8_t v_bNeg_6565_; uint8_t v_dNeg_6566_;
v_diff_6562_ = lean_uint64_sub(v___y_6561_, v_y0_6521_);
v___x_6563_ = 9223372036854775808ULL;
v_aNeg_6564_ = lean_uint64_dec_le(v___x_6563_, v___y_6561_);
v_bNeg_6565_ = lean_uint64_dec_le(v___x_6563_, v_y0_6521_);
v_dNeg_6566_ = lean_uint64_dec_le(v___x_6563_, v_diff_6562_);
if (v_aNeg_6564_ == 0)
{
if (v_bNeg_6565_ == 0)
{
v___y_6553_ = v_diff_6562_;
goto v___jp_6552_;
}
else
{
if (v_dNeg_6566_ == 0)
{
v___y_6553_ = v_diff_6562_;
goto v___jp_6552_;
}
else
{
uint64_t v___x_6567_;
v___x_6567_ = 9223372036854775807ULL;
v___y_6553_ = v___x_6567_;
goto v___jp_6552_;
}
}
}
else
{
if (v_bNeg_6565_ == 0)
{
if (v_dNeg_6566_ == 0)
{
v___y_6553_ = v___x_6563_;
goto v___jp_6552_;
}
else
{
v___y_6553_ = v_diff_6562_;
goto v___jp_6552_;
}
}
else
{
v___y_6553_ = v_diff_6562_;
goto v___jp_6552_;
}
}
}
v___jp_6573_:
{
if (v_dNeg_6572_ == 0)
{
v___y_6561_ = v___x_6569_;
goto v___jp_6560_;
}
else
{
if (v___y_6574_ == 0)
{
v___y_6561_ = v_diff_6568_;
goto v___jp_6560_;
}
else
{
v___y_6561_ = v___x_6569_;
goto v___jp_6560_;
}
}
}
v___jp_6575_:
{
if (v_aNeg_6570_ == 0)
{
v___y_6561_ = v_diff_6568_;
goto v___jp_6560_;
}
else
{
if (v_bNeg_6571_ == 0)
{
v___y_6574_ = v___y_6576_;
goto v___jp_6573_;
}
else
{
if (v___y_6576_ == 0)
{
v___y_6561_ = v_diff_6568_;
goto v___jp_6560_;
}
else
{
v___y_6574_ = v___y_6576_;
goto v___jp_6573_;
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_scroll_policy_step(uint8_t v_opKind_6919_, uint8_t v_pinned_6920_, uint8_t v_intent_6921_, uint8_t v_resized_6922_, uint64_t v_curTop_6923_, uint64_t v_height_6924_, uint64_t v_client_6925_, uint64_t v_arg_6926_){
_start:
{
uint64_t v___y_6928_; uint32_t v___y_6929_; uint8_t v___y_6939_; uint64_t v___y_6940_; uint8_t v___y_6944_; uint64_t v___y_6945_; uint64_t v___y_6946_; uint8_t v___y_6951_; uint64_t v___y_6952_; uint64_t v___y_6953_; uint8_t v___y_6959_; uint64_t v___y_6960_; uint64_t v___y_6961_; uint8_t v___y_6966_; uint64_t v___y_6967_; uint8_t v___y_6968_; uint64_t v___y_6969_; uint8_t v___y_6970_; uint64_t v___y_6971_; uint8_t v___y_6973_; uint8_t v___y_6974_; uint8_t v___y_6983_; uint64_t v___y_6984_; uint64_t v___y_6985_; uint8_t v___y_6990_; uint64_t v___y_6991_; uint64_t v___y_6992_; uint8_t v___y_6997_; uint64_t v___y_6998_; uint64_t v___y_6999_; uint64_t v___y_7000_; uint8_t v___y_7006_; uint64_t v___y_7007_; uint64_t v___y_7008_; uint64_t v___y_7009_; uint8_t v___y_7014_; uint64_t v___y_7015_; uint64_t v___y_7016_; uint8_t v___y_7017_; uint64_t v___y_7018_; uint8_t v___y_7019_; uint64_t v___y_7020_; uint8_t v___y_7022_; uint8_t v___y_7023_; uint64_t v___y_7024_; uint8_t v___y_7033_; uint64_t v___y_7034_; uint64_t v___y_7035_; uint8_t v___y_7040_; uint8_t v___y_7041_; uint8_t v___y_7042_; uint64_t v___y_7043_; uint64_t v___y_7044_; uint64_t v___y_7045_; uint8_t v___y_7047_; uint8_t v___y_7048_; uint8_t v___y_7078_; uint8_t v___y_7079_; uint8_t v___y_7080_; uint64_t v___y_7081_; uint8_t v___y_7087_; uint8_t v___y_7088_; uint8_t v___y_7089_; uint64_t v___y_7090_; uint8_t v___y_7096_; uint8_t v___y_7097_; uint8_t v___y_7098_; uint64_t v___y_7099_; uint8_t v___y_7100_; uint8_t v___y_7101_; uint64_t v___y_7102_; uint8_t v___y_7104_; uint8_t v___y_7105_; uint8_t v___y_7106_; uint64_t v___y_7107_; uint8_t v___y_7115_; uint8_t v___y_7116_; uint8_t v___y_7117_; uint8_t v___y_7118_; uint64_t v___y_7119_; uint8_t v___y_7120_; uint64_t v___y_7121_; uint64_t v___y_7123_; uint8_t v___y_7124_; uint8_t v___y_7125_; uint8_t v___y_7126_; uint8_t v___y_7127_; uint64_t v___y_7138_; uint8_t v___y_7139_; uint8_t v___y_7140_; uint8_t v___y_7141_; uint8_t v___y_7142_; uint8_t v___y_7144_; uint8_t v___y_7145_; uint8_t v___y_7146_; uint8_t v___y_7147_; uint8_t v___y_7148_; uint64_t v___y_7149_; uint8_t v___y_7152_; uint8_t v___y_7153_; uint8_t v___y_7154_; uint8_t v___y_7155_; uint8_t v___y_7156_; uint64_t v___y_7157_; uint64_t v___y_7158_; uint8_t v___y_7163_; uint8_t v___y_7164_; uint8_t v___y_7165_; uint8_t v___y_7166_; uint8_t v___y_7167_; uint64_t v___y_7168_; uint64_t v___y_7169_; uint8_t v___y_7175_; uint8_t v___y_7176_; uint8_t v___y_7177_; uint8_t v___y_7178_; uint8_t v___y_7179_; uint64_t v___y_7180_; uint64_t v___y_7181_; uint64_t v___y_7186_; uint8_t v___y_7187_; uint8_t v___y_7188_; uint8_t v___y_7189_; uint8_t v___y_7190_; uint8_t v___y_7191_; uint8_t v___y_7192_; uint8_t v___y_7193_; uint64_t v___y_7194_; uint64_t v___y_7195_; uint8_t v___y_7197_; uint8_t v___y_7198_; uint8_t v___y_7199_; uint8_t v___y_7200_; uint8_t v___y_7201_; uint8_t v___y_7212_; uint8_t v___y_7213_; uint8_t v___y_7214_; uint8_t v___y_7215_; uint64_t v___y_7216_; uint64_t v___y_7217_; uint8_t v___y_7218_; uint8_t v___y_7220_; uint8_t v___y_7221_; uint64_t v___y_7222_; uint8_t v___y_7223_; uint8_t v___y_7224_; uint64_t v___y_7225_; uint8_t v___y_7232_; uint8_t v___y_7233_; uint8_t v___y_7234_; uint8_t v___y_7235_; uint64_t v___y_7236_; uint8_t v___y_7247_; uint8_t v___y_7248_; uint8_t v___y_7249_; uint8_t v___y_7250_; uint64_t v___y_7251_; uint64_t v___y_7252_; uint8_t v___y_7257_; uint8_t v___y_7258_; uint8_t v___y_7259_; uint64_t v___y_7260_; uint8_t v___y_7261_; uint64_t v___y_7262_; uint8_t v___y_7268_; uint8_t v___y_7269_; uint8_t v___y_7270_; uint8_t v___y_7271_; uint64_t v___y_7272_; uint64_t v___y_7273_; uint8_t v___y_7278_; uint64_t v___y_7279_; uint8_t v___y_7280_; uint8_t v___y_7281_; uint8_t v___y_7282_; uint64_t v___y_7283_; uint8_t v___y_7284_; uint64_t v___y_7285_; uint8_t v___y_7286_; uint8_t v___y_7288_; uint8_t v___y_7289_; uint8_t v___y_7290_; uint8_t v___y_7291_; uint32_t v___y_7300_; uint32_t v___y_7301_; uint8_t v___y_7302_; uint32_t v___y_7329_; uint32_t v___y_7330_; uint32_t v___y_7336_; uint32_t v___y_7337_; uint32_t v___y_7343_; uint32_t v___y_7344_; uint32_t v___y_7350_; uint32_t v___y_7351_; uint32_t v___y_7357_; uint64_t v___y_7358_; uint32_t v___y_7364_; uint8_t v___x_7369_; uint8_t v___x_7370_;
v___x_7369_ = 1;
v___x_7370_ = lean_uint8_dec_eq(v_pinned_6920_, v___x_7369_);
if (v___x_7370_ == 0)
{
uint32_t v___x_7371_;
v___x_7371_ = 0;
v___y_7364_ = v___x_7371_;
goto v___jp_7363_;
}
else
{
uint32_t v___x_7372_;
v___x_7372_ = 512;
v___y_7364_ = v___x_7372_;
goto v___jp_7363_;
}
v___jp_6927_:
{
uint32_t v___x_6930_; uint32_t v_lo32_6931_; uint32_t v_hi32_6932_; uint64_t v___x_6933_; uint64_t v___x_6934_; uint64_t v___x_6935_; uint64_t v___x_6936_; uint64_t v___x_6937_;
v___x_6930_ = 257;
v_lo32_6931_ = lean_uint32_lor(v___x_6930_, v___y_6929_);
v_hi32_6932_ = lean_uint64_to_uint32(v___y_6928_);
v___x_6933_ = lean_uint32_to_uint64(v_lo32_6931_);
v___x_6934_ = lean_uint32_to_uint64(v_hi32_6932_);
v___x_6935_ = 32ULL;
v___x_6936_ = lean_uint64_shift_left(v___x_6934_, v___x_6935_);
v___x_6937_ = lean_uint64_lor(v___x_6933_, v___x_6936_);
return v___x_6937_;
}
v___jp_6938_:
{
if (v___y_6939_ == 0)
{
uint32_t v___x_6941_;
v___x_6941_ = 0;
v___y_6928_ = v___y_6940_;
v___y_6929_ = v___x_6941_;
goto v___jp_6927_;
}
else
{
uint32_t v___x_6942_;
v___x_6942_ = 512;
v___y_6928_ = v___y_6940_;
v___y_6929_ = v___x_6942_;
goto v___jp_6927_;
}
}
v___jp_6943_:
{
uint64_t v___x_6947_; uint64_t v___x_6948_; uint8_t v___x_6949_;
v___x_6947_ = 9223372036854775808ULL;
v___x_6948_ = lean_uint64_add(v___y_6946_, v___x_6947_);
v___x_6949_ = lean_uint64_dec_lt(v___x_6947_, v___x_6948_);
if (v___x_6949_ == 0)
{
v___y_6939_ = v___y_6944_;
v___y_6940_ = v___y_6945_;
goto v___jp_6938_;
}
else
{
v___y_6939_ = v___y_6944_;
v___y_6940_ = v___y_6946_;
goto v___jp_6938_;
}
}
v___jp_6950_:
{
uint64_t v___x_6954_; uint64_t v___x_6955_; uint64_t v___x_6956_; uint8_t v___x_6957_;
v___x_6954_ = 9223372036854775808ULL;
v___x_6955_ = lean_uint64_add(v_arg_6926_, v___x_6954_);
v___x_6956_ = lean_uint64_add(v___y_6953_, v___x_6954_);
v___x_6957_ = lean_uint64_dec_le(v___x_6955_, v___x_6956_);
if (v___x_6957_ == 0)
{
v___y_6944_ = v___y_6951_;
v___y_6945_ = v___y_6952_;
v___y_6946_ = v___y_6953_;
goto v___jp_6943_;
}
else
{
v___y_6944_ = v___y_6951_;
v___y_6945_ = v___y_6952_;
v___y_6946_ = v_arg_6926_;
goto v___jp_6943_;
}
}
v___jp_6958_:
{
uint64_t v___x_6962_; uint64_t v___x_6963_; uint8_t v___x_6964_;
v___x_6962_ = 9223372036854775808ULL;
v___x_6963_ = lean_uint64_add(v___y_6961_, v___x_6962_);
v___x_6964_ = lean_uint64_dec_lt(v___x_6962_, v___x_6963_);
if (v___x_6964_ == 0)
{
v___y_6951_ = v___y_6959_;
v___y_6952_ = v___y_6960_;
v___y_6953_ = v___y_6960_;
goto v___jp_6950_;
}
else
{
v___y_6951_ = v___y_6959_;
v___y_6952_ = v___y_6960_;
v___y_6953_ = v___y_6961_;
goto v___jp_6950_;
}
}
v___jp_6965_:
{
if (v___y_6968_ == 0)
{
v___y_6959_ = v___y_6966_;
v___y_6960_ = v___y_6971_;
v___y_6961_ = v___y_6969_;
goto v___jp_6958_;
}
else
{
if (v___y_6970_ == 0)
{
v___y_6959_ = v___y_6966_;
v___y_6960_ = v___y_6971_;
v___y_6961_ = v___y_6967_;
goto v___jp_6958_;
}
else
{
v___y_6959_ = v___y_6966_;
v___y_6960_ = v___y_6971_;
v___y_6961_ = v___y_6969_;
goto v___jp_6958_;
}
}
}
v___jp_6972_:
{
uint64_t v___x_6975_; uint64_t v_diff_6976_; uint64_t v___x_6977_; uint8_t v_aNeg_6978_; uint8_t v_bNeg_6979_; uint8_t v_dNeg_6980_;
v___x_6975_ = 0ULL;
v_diff_6976_ = lean_uint64_sub(v_height_6924_, v_client_6925_);
v___x_6977_ = 9223372036854775808ULL;
v_aNeg_6978_ = lean_uint64_dec_le(v___x_6977_, v_height_6924_);
v_bNeg_6979_ = lean_uint64_dec_le(v___x_6977_, v_client_6925_);
v_dNeg_6980_ = lean_uint64_dec_le(v___x_6977_, v_diff_6976_);
if (v_aNeg_6978_ == 0)
{
if (v_bNeg_6979_ == 0)
{
v___y_6959_ = v___y_6974_;
v___y_6960_ = v___x_6975_;
v___y_6961_ = v_diff_6976_;
goto v___jp_6958_;
}
else
{
if (v_dNeg_6980_ == 0)
{
v___y_6959_ = v___y_6974_;
v___y_6960_ = v___x_6975_;
v___y_6961_ = v_diff_6976_;
goto v___jp_6958_;
}
else
{
uint64_t v___x_6981_;
v___x_6981_ = 9223372036854775807ULL;
v___y_6959_ = v___y_6974_;
v___y_6960_ = v___x_6975_;
v___y_6961_ = v___x_6981_;
goto v___jp_6958_;
}
}
}
else
{
if (v_bNeg_6979_ == 0)
{
v___y_6966_ = v___y_6974_;
v___y_6967_ = v_diff_6976_;
v___y_6968_ = v_dNeg_6980_;
v___y_6969_ = v___x_6977_;
v___y_6970_ = v___y_6973_;
v___y_6971_ = v___x_6975_;
goto v___jp_6965_;
}
else
{
if (v___y_6973_ == 0)
{
v___y_6959_ = v___y_6974_;
v___y_6960_ = v___x_6975_;
v___y_6961_ = v_diff_6976_;
goto v___jp_6958_;
}
else
{
v___y_6966_ = v___y_6974_;
v___y_6967_ = v_diff_6976_;
v___y_6968_ = v_dNeg_6980_;
v___y_6969_ = v___x_6977_;
v___y_6970_ = v___y_6973_;
v___y_6971_ = v___x_6975_;
goto v___jp_6965_;
}
}
}
}
v___jp_6982_:
{
uint64_t v___x_6986_; uint64_t v___x_6987_; uint8_t v___x_6988_;
v___x_6986_ = 9223372036854775808ULL;
v___x_6987_ = lean_uint64_add(v___y_6985_, v___x_6986_);
v___x_6988_ = lean_uint64_dec_lt(v___x_6986_, v___x_6987_);
if (v___x_6988_ == 0)
{
v___y_6939_ = v___y_6983_;
v___y_6940_ = v___y_6984_;
goto v___jp_6938_;
}
else
{
v___y_6939_ = v___y_6983_;
v___y_6940_ = v___y_6985_;
goto v___jp_6938_;
}
}
v___jp_6989_:
{
uint64_t v___x_6993_; uint64_t v___x_6994_; uint8_t v___x_6995_;
v___x_6993_ = 9223372036854775808ULL;
v___x_6994_ = lean_uint64_add(v___y_6992_, v___x_6993_);
v___x_6995_ = lean_uint64_dec_lt(v___x_6993_, v___x_6994_);
if (v___x_6995_ == 0)
{
v___y_6939_ = v___y_6990_;
v___y_6940_ = v___y_6991_;
goto v___jp_6938_;
}
else
{
v___y_6939_ = v___y_6990_;
v___y_6940_ = v___y_6992_;
goto v___jp_6938_;
}
}
v___jp_6996_:
{
uint64_t v___x_7001_; uint64_t v___x_7002_; uint64_t v___x_7003_; uint8_t v___x_7004_;
v___x_7001_ = 9223372036854775808ULL;
v___x_7002_ = lean_uint64_add(v___y_6999_, v___x_7001_);
v___x_7003_ = lean_uint64_add(v___y_7000_, v___x_7001_);
v___x_7004_ = lean_uint64_dec_le(v___x_7002_, v___x_7003_);
if (v___x_7004_ == 0)
{
v___y_6990_ = v___y_6997_;
v___y_6991_ = v___y_6998_;
v___y_6992_ = v___y_7000_;
goto v___jp_6989_;
}
else
{
v___y_6990_ = v___y_6997_;
v___y_6991_ = v___y_6998_;
v___y_6992_ = v___y_6999_;
goto v___jp_6989_;
}
}
v___jp_7005_:
{
uint64_t v___x_7010_; uint64_t v___x_7011_; uint8_t v___x_7012_;
v___x_7010_ = 9223372036854775808ULL;
v___x_7011_ = lean_uint64_add(v___y_7009_, v___x_7010_);
v___x_7012_ = lean_uint64_dec_lt(v___x_7010_, v___x_7011_);
if (v___x_7012_ == 0)
{
v___y_6997_ = v___y_7006_;
v___y_6998_ = v___y_7007_;
v___y_6999_ = v___y_7008_;
v___y_7000_ = v___y_7007_;
goto v___jp_6996_;
}
else
{
v___y_6997_ = v___y_7006_;
v___y_6998_ = v___y_7007_;
v___y_6999_ = v___y_7008_;
v___y_7000_ = v___y_7009_;
goto v___jp_6996_;
}
}
v___jp_7013_:
{
if (v___y_7017_ == 0)
{
v___y_7006_ = v___y_7014_;
v___y_7007_ = v___y_7018_;
v___y_7008_ = v___y_7020_;
v___y_7009_ = v___y_7015_;
goto v___jp_7005_;
}
else
{
if (v___y_7019_ == 0)
{
v___y_7006_ = v___y_7014_;
v___y_7007_ = v___y_7018_;
v___y_7008_ = v___y_7020_;
v___y_7009_ = v___y_7016_;
goto v___jp_7005_;
}
else
{
v___y_7006_ = v___y_7014_;
v___y_7007_ = v___y_7018_;
v___y_7008_ = v___y_7020_;
v___y_7009_ = v___y_7015_;
goto v___jp_7005_;
}
}
}
v___jp_7021_:
{
uint64_t v___x_7025_; uint64_t v_diff_7026_; uint64_t v___x_7027_; uint8_t v_aNeg_7028_; uint8_t v_bNeg_7029_; uint8_t v_dNeg_7030_;
v___x_7025_ = 0ULL;
v_diff_7026_ = lean_uint64_sub(v_height_6924_, v_client_6925_);
v___x_7027_ = 9223372036854775808ULL;
v_aNeg_7028_ = lean_uint64_dec_le(v___x_7027_, v_height_6924_);
v_bNeg_7029_ = lean_uint64_dec_le(v___x_7027_, v_client_6925_);
v_dNeg_7030_ = lean_uint64_dec_le(v___x_7027_, v_diff_7026_);
if (v_aNeg_7028_ == 0)
{
if (v_bNeg_7029_ == 0)
{
v___y_7006_ = v___y_7022_;
v___y_7007_ = v___x_7025_;
v___y_7008_ = v___y_7024_;
v___y_7009_ = v_diff_7026_;
goto v___jp_7005_;
}
else
{
if (v_dNeg_7030_ == 0)
{
v___y_7006_ = v___y_7022_;
v___y_7007_ = v___x_7025_;
v___y_7008_ = v___y_7024_;
v___y_7009_ = v_diff_7026_;
goto v___jp_7005_;
}
else
{
uint64_t v___x_7031_;
v___x_7031_ = 9223372036854775807ULL;
v___y_7006_ = v___y_7022_;
v___y_7007_ = v___x_7025_;
v___y_7008_ = v___y_7024_;
v___y_7009_ = v___x_7031_;
goto v___jp_7005_;
}
}
}
else
{
if (v_bNeg_7029_ == 0)
{
v___y_7014_ = v___y_7022_;
v___y_7015_ = v___x_7027_;
v___y_7016_ = v_diff_7026_;
v___y_7017_ = v_dNeg_7030_;
v___y_7018_ = v___x_7025_;
v___y_7019_ = v___y_7023_;
v___y_7020_ = v___y_7024_;
goto v___jp_7013_;
}
else
{
if (v___y_7023_ == 0)
{
v___y_7006_ = v___y_7022_;
v___y_7007_ = v___x_7025_;
v___y_7008_ = v___y_7024_;
v___y_7009_ = v_diff_7026_;
goto v___jp_7005_;
}
else
{
v___y_7014_ = v___y_7022_;
v___y_7015_ = v___x_7027_;
v___y_7016_ = v_diff_7026_;
v___y_7017_ = v_dNeg_7030_;
v___y_7018_ = v___x_7025_;
v___y_7019_ = v___y_7023_;
v___y_7020_ = v___y_7024_;
goto v___jp_7013_;
}
}
}
}
v___jp_7032_:
{
uint64_t v___x_7036_; uint64_t v___x_7037_; uint8_t v___x_7038_;
v___x_7036_ = 9223372036854775808ULL;
v___x_7037_ = lean_uint64_add(v___y_7035_, v___x_7036_);
v___x_7038_ = lean_uint64_dec_lt(v___x_7036_, v___x_7037_);
if (v___x_7038_ == 0)
{
v___y_6939_ = v___y_7033_;
v___y_6940_ = v___y_7034_;
goto v___jp_6938_;
}
else
{
v___y_6939_ = v___y_7033_;
v___y_6940_ = v___y_7035_;
goto v___jp_6938_;
}
}
v___jp_7039_:
{
if (v___y_7040_ == 0)
{
v___y_7033_ = v___y_7042_;
v___y_7034_ = v___y_7045_;
v___y_7035_ = v___y_7043_;
goto v___jp_7032_;
}
else
{
v___y_7033_ = v___y_7042_;
v___y_7034_ = v___y_7045_;
v___y_7035_ = v___y_7044_;
goto v___jp_7032_;
}
}
v___jp_7046_:
{
uint8_t v___x_7049_; uint8_t v___x_7050_;
v___x_7049_ = 0;
v___x_7050_ = lean_uint8_dec_eq(v_opKind_6919_, v___x_7049_);
if (v___x_7050_ == 0)
{
uint8_t v___x_7051_; uint8_t v___x_7052_;
v___x_7051_ = 1;
v___x_7052_ = lean_uint8_dec_eq(v_opKind_6919_, v___x_7051_);
if (v___x_7052_ == 0)
{
uint8_t v___x_7053_; uint8_t v___x_7054_;
v___x_7053_ = 2;
v___x_7054_ = lean_uint8_dec_eq(v_opKind_6919_, v___x_7053_);
if (v___x_7054_ == 0)
{
uint64_t v___x_7055_; uint64_t v_diff_7056_; uint64_t v___x_7057_; uint8_t v_aNeg_7058_; uint8_t v_bNeg_7059_; uint8_t v_dNeg_7060_;
v___x_7055_ = 0ULL;
v_diff_7056_ = lean_uint64_sub(v_height_6924_, v_client_6925_);
v___x_7057_ = 9223372036854775808ULL;
v_aNeg_7058_ = lean_uint64_dec_le(v___x_7057_, v_height_6924_);
v_bNeg_7059_ = lean_uint64_dec_le(v___x_7057_, v_client_6925_);
v_dNeg_7060_ = lean_uint64_dec_le(v___x_7057_, v_diff_7056_);
if (v_aNeg_7058_ == 0)
{
if (v_bNeg_7059_ == 0)
{
v___y_6983_ = v___y_7048_;
v___y_6984_ = v___x_7055_;
v___y_6985_ = v_diff_7056_;
goto v___jp_6982_;
}
else
{
if (v_dNeg_7060_ == 0)
{
v___y_6983_ = v___y_7048_;
v___y_6984_ = v___x_7055_;
v___y_6985_ = v_diff_7056_;
goto v___jp_6982_;
}
else
{
uint64_t v___x_7061_;
v___x_7061_ = 9223372036854775807ULL;
v___y_6983_ = v___y_7048_;
v___y_6984_ = v___x_7055_;
v___y_6985_ = v___x_7061_;
goto v___jp_6982_;
}
}
}
else
{
if (v_bNeg_7059_ == 0)
{
if (v_dNeg_7060_ == 0)
{
v___y_6983_ = v___y_7048_;
v___y_6984_ = v___x_7055_;
v___y_6985_ = v___x_7057_;
goto v___jp_6982_;
}
else
{
v___y_6983_ = v___y_7048_;
v___y_6984_ = v___x_7055_;
v___y_6985_ = v_diff_7056_;
goto v___jp_6982_;
}
}
else
{
v___y_6983_ = v___y_7048_;
v___y_6984_ = v___x_7055_;
v___y_6985_ = v_diff_7056_;
goto v___jp_6982_;
}
}
}
else
{
v___y_6973_ = v___x_7050_;
v___y_6974_ = v___y_7048_;
goto v___jp_6972_;
}
}
else
{
v___y_6973_ = v___x_7050_;
v___y_6974_ = v___y_7048_;
goto v___jp_6972_;
}
}
else
{
uint8_t v___x_7062_; uint8_t v___x_7063_;
v___x_7062_ = 1;
v___x_7063_ = lean_uint8_dec_eq(v_pinned_6920_, v___x_7062_);
if (v___x_7063_ == 0)
{
uint64_t v_sum_7064_; uint64_t v___x_7065_; uint8_t v_aNeg_7066_; uint8_t v_bNeg_7067_; uint8_t v_sNeg_7068_;
v_sum_7064_ = lean_uint64_add(v_curTop_6923_, v_arg_6926_);
v___x_7065_ = 9223372036854775808ULL;
v_aNeg_7066_ = lean_uint64_dec_le(v___x_7065_, v_curTop_6923_);
v_bNeg_7067_ = lean_uint64_dec_le(v___x_7065_, v_arg_6926_);
v_sNeg_7068_ = lean_uint64_dec_le(v___x_7065_, v_sum_7064_);
if (v_aNeg_7066_ == 0)
{
if (v_bNeg_7067_ == 0)
{
if (v_sNeg_7068_ == 0)
{
v___y_7022_ = v___y_7048_;
v___y_7023_ = v___x_7063_;
v___y_7024_ = v_sum_7064_;
goto v___jp_7021_;
}
else
{
uint64_t v___x_7069_;
v___x_7069_ = 9223372036854775807ULL;
v___y_7022_ = v___y_7048_;
v___y_7023_ = v___x_7063_;
v___y_7024_ = v___x_7069_;
goto v___jp_7021_;
}
}
else
{
v___y_7022_ = v___y_7048_;
v___y_7023_ = v___x_7063_;
v___y_7024_ = v_sum_7064_;
goto v___jp_7021_;
}
}
else
{
if (v_bNeg_7067_ == 0)
{
v___y_7022_ = v___y_7048_;
v___y_7023_ = v___x_7063_;
v___y_7024_ = v_sum_7064_;
goto v___jp_7021_;
}
else
{
if (v_sNeg_7068_ == 0)
{
v___y_7022_ = v___y_7048_;
v___y_7023_ = v___x_7063_;
v___y_7024_ = v___x_7065_;
goto v___jp_7021_;
}
else
{
v___y_7022_ = v___y_7048_;
v___y_7023_ = v___x_7063_;
v___y_7024_ = v_sum_7064_;
goto v___jp_7021_;
}
}
}
}
else
{
uint64_t v___x_7070_; uint64_t v_diff_7071_; uint64_t v___x_7072_; uint8_t v_aNeg_7073_; uint8_t v_bNeg_7074_; uint8_t v_dNeg_7075_;
v___x_7070_ = 0ULL;
v_diff_7071_ = lean_uint64_sub(v_height_6924_, v_client_6925_);
v___x_7072_ = 9223372036854775808ULL;
v_aNeg_7073_ = lean_uint64_dec_le(v___x_7072_, v_height_6924_);
v_bNeg_7074_ = lean_uint64_dec_le(v___x_7072_, v_client_6925_);
v_dNeg_7075_ = lean_uint64_dec_le(v___x_7072_, v_diff_7071_);
if (v_aNeg_7073_ == 0)
{
if (v_bNeg_7074_ == 0)
{
v___y_7033_ = v___y_7048_;
v___y_7034_ = v___x_7070_;
v___y_7035_ = v_diff_7071_;
goto v___jp_7032_;
}
else
{
if (v_dNeg_7075_ == 0)
{
v___y_7033_ = v___y_7048_;
v___y_7034_ = v___x_7070_;
v___y_7035_ = v_diff_7071_;
goto v___jp_7032_;
}
else
{
uint64_t v___x_7076_;
v___x_7076_ = 9223372036854775807ULL;
v___y_7033_ = v___y_7048_;
v___y_7034_ = v___x_7070_;
v___y_7035_ = v___x_7076_;
goto v___jp_7032_;
}
}
}
else
{
if (v_bNeg_7074_ == 0)
{
v___y_7040_ = v_dNeg_7075_;
v___y_7041_ = v___y_7047_;
v___y_7042_ = v___y_7048_;
v___y_7043_ = v___x_7072_;
v___y_7044_ = v_diff_7071_;
v___y_7045_ = v___x_7070_;
goto v___jp_7039_;
}
else
{
v___y_7033_ = v___y_7048_;
v___y_7034_ = v___x_7070_;
v___y_7035_ = v_diff_7071_;
goto v___jp_7032_;
}
}
}
}
}
v___jp_7077_:
{
uint64_t v___x_7082_; uint64_t v___x_7083_; uint64_t v___x_7084_; uint8_t v___x_7085_;
v___x_7082_ = 9223372036854775808ULL;
v___x_7083_ = lean_uint64_add(v___y_7081_, v___x_7082_);
v___x_7084_ = 9223372036854775832ULL;
v___x_7085_ = lean_uint64_dec_lt(v___x_7083_, v___x_7084_);
if (v___x_7085_ == 0)
{
v___y_7047_ = v___y_7080_;
v___y_7048_ = v___y_7079_;
goto v___jp_7046_;
}
else
{
v___y_7047_ = v___y_7080_;
v___y_7048_ = v___y_7078_;
goto v___jp_7046_;
}
}
v___jp_7086_:
{
uint64_t v___x_7091_; uint64_t v___x_7092_; uint64_t v___x_7093_; uint8_t v___x_7094_;
v___x_7091_ = 9223372036854775808ULL;
v___x_7092_ = 9223372036854775832ULL;
v___x_7093_ = lean_uint64_add(v___y_7090_, v___x_7091_);
v___x_7094_ = lean_uint64_dec_le(v___x_7092_, v___x_7093_);
if (v___x_7094_ == 0)
{
v___y_7047_ = v___y_7089_;
v___y_7048_ = v___y_7088_;
goto v___jp_7046_;
}
else
{
v___y_7047_ = v___y_7089_;
v___y_7048_ = v___y_7087_;
goto v___jp_7046_;
}
}
v___jp_7095_:
{
if (v___y_7096_ == 0)
{
v___y_7087_ = v___y_7097_;
v___y_7088_ = v___y_7100_;
v___y_7089_ = v___y_7101_;
v___y_7090_ = v___y_7099_;
goto v___jp_7086_;
}
else
{
if (v___y_7098_ == 0)
{
v___y_7087_ = v___y_7097_;
v___y_7088_ = v___y_7100_;
v___y_7089_ = v___y_7101_;
v___y_7090_ = v___y_7102_;
goto v___jp_7086_;
}
else
{
v___y_7087_ = v___y_7097_;
v___y_7088_ = v___y_7100_;
v___y_7089_ = v___y_7101_;
v___y_7090_ = v___y_7099_;
goto v___jp_7086_;
}
}
}
v___jp_7103_:
{
uint64_t v_diff_7108_; uint64_t v___x_7109_; uint8_t v_aNeg_7110_; uint8_t v_bNeg_7111_; uint8_t v_dNeg_7112_;
v_diff_7108_ = lean_uint64_sub(v___y_7107_, v_client_6925_);
v___x_7109_ = 9223372036854775808ULL;
v_aNeg_7110_ = lean_uint64_dec_le(v___x_7109_, v___y_7107_);
v_bNeg_7111_ = lean_uint64_dec_le(v___x_7109_, v_client_6925_);
v_dNeg_7112_ = lean_uint64_dec_le(v___x_7109_, v_diff_7108_);
if (v_aNeg_7110_ == 0)
{
if (v_bNeg_7111_ == 0)
{
v___y_7087_ = v___y_7104_;
v___y_7088_ = v___y_7105_;
v___y_7089_ = v___y_7106_;
v___y_7090_ = v_diff_7108_;
goto v___jp_7086_;
}
else
{
if (v_dNeg_7112_ == 0)
{
v___y_7087_ = v___y_7104_;
v___y_7088_ = v___y_7105_;
v___y_7089_ = v___y_7106_;
v___y_7090_ = v_diff_7108_;
goto v___jp_7086_;
}
else
{
uint64_t v___x_7113_;
v___x_7113_ = 9223372036854775807ULL;
v___y_7087_ = v___y_7104_;
v___y_7088_ = v___y_7105_;
v___y_7089_ = v___y_7106_;
v___y_7090_ = v___x_7113_;
goto v___jp_7086_;
}
}
}
else
{
if (v_bNeg_7111_ == 0)
{
v___y_7096_ = v_dNeg_7112_;
v___y_7097_ = v___y_7104_;
v___y_7098_ = v___y_7104_;
v___y_7099_ = v___x_7109_;
v___y_7100_ = v___y_7105_;
v___y_7101_ = v___y_7106_;
v___y_7102_ = v_diff_7108_;
goto v___jp_7095_;
}
else
{
if (v___y_7104_ == 0)
{
v___y_7087_ = v___y_7104_;
v___y_7088_ = v___y_7105_;
v___y_7089_ = v___y_7106_;
v___y_7090_ = v_diff_7108_;
goto v___jp_7086_;
}
else
{
v___y_7096_ = v_dNeg_7112_;
v___y_7097_ = v___y_7104_;
v___y_7098_ = v___y_7104_;
v___y_7099_ = v___x_7109_;
v___y_7100_ = v___y_7105_;
v___y_7101_ = v___y_7106_;
v___y_7102_ = v_diff_7108_;
goto v___jp_7095_;
}
}
}
}
v___jp_7114_:
{
if (v___y_7120_ == 0)
{
v___y_7104_ = v___y_7116_;
v___y_7105_ = v___y_7117_;
v___y_7106_ = v___y_7118_;
v___y_7107_ = v___y_7121_;
goto v___jp_7103_;
}
else
{
if (v___y_7115_ == 0)
{
v___y_7104_ = v___y_7116_;
v___y_7105_ = v___y_7117_;
v___y_7106_ = v___y_7118_;
v___y_7107_ = v___y_7119_;
goto v___jp_7103_;
}
else
{
v___y_7104_ = v___y_7116_;
v___y_7105_ = v___y_7117_;
v___y_7106_ = v___y_7118_;
v___y_7107_ = v___y_7121_;
goto v___jp_7103_;
}
}
}
v___jp_7122_:
{
if (v___y_7127_ == 0)
{
v___y_7047_ = v___y_7126_;
v___y_7048_ = v___y_7125_;
goto v___jp_7046_;
}
else
{
uint64_t v___x_7128_; uint64_t v___x_7129_; uint64_t v___x_7130_; uint8_t v___x_7131_;
v___x_7128_ = 9223372036854775808ULL;
v___x_7129_ = lean_uint64_add(v___y_7123_, v___x_7128_);
v___x_7130_ = lean_uint64_add(v_curTop_6923_, v___x_7128_);
v___x_7131_ = lean_uint64_dec_lt(v___x_7129_, v___x_7130_);
if (v___x_7131_ == 0)
{
v___y_7047_ = v___y_7126_;
v___y_7048_ = v___y_7125_;
goto v___jp_7046_;
}
else
{
uint64_t v_diff_7132_; uint8_t v_aNeg_7133_; uint8_t v_bNeg_7134_; uint8_t v_dNeg_7135_;
v_diff_7132_ = lean_uint64_sub(v_height_6924_, v___y_7123_);
v_aNeg_7133_ = lean_uint64_dec_le(v___x_7128_, v_height_6924_);
v_bNeg_7134_ = lean_uint64_dec_le(v___x_7128_, v___y_7123_);
v_dNeg_7135_ = lean_uint64_dec_le(v___x_7128_, v_diff_7132_);
if (v_aNeg_7133_ == 0)
{
if (v_bNeg_7134_ == 0)
{
v___y_7104_ = v___y_7124_;
v___y_7105_ = v___y_7125_;
v___y_7106_ = v___y_7126_;
v___y_7107_ = v_diff_7132_;
goto v___jp_7103_;
}
else
{
if (v_dNeg_7135_ == 0)
{
v___y_7104_ = v___y_7124_;
v___y_7105_ = v___y_7125_;
v___y_7106_ = v___y_7126_;
v___y_7107_ = v_diff_7132_;
goto v___jp_7103_;
}
else
{
uint64_t v___x_7136_;
v___x_7136_ = 9223372036854775807ULL;
v___y_7104_ = v___y_7124_;
v___y_7105_ = v___y_7125_;
v___y_7106_ = v___y_7126_;
v___y_7107_ = v___x_7136_;
goto v___jp_7103_;
}
}
}
else
{
if (v_bNeg_7134_ == 0)
{
v___y_7115_ = v___y_7124_;
v___y_7116_ = v___y_7124_;
v___y_7117_ = v___y_7125_;
v___y_7118_ = v___y_7126_;
v___y_7119_ = v_diff_7132_;
v___y_7120_ = v_dNeg_7135_;
v___y_7121_ = v___x_7128_;
goto v___jp_7114_;
}
else
{
if (v___y_7124_ == 0)
{
v___y_7104_ = v___y_7124_;
v___y_7105_ = v___y_7125_;
v___y_7106_ = v___y_7126_;
v___y_7107_ = v_diff_7132_;
goto v___jp_7103_;
}
else
{
v___y_7115_ = v___y_7124_;
v___y_7116_ = v___y_7124_;
v___y_7117_ = v___y_7125_;
v___y_7118_ = v___y_7126_;
v___y_7119_ = v_diff_7132_;
v___y_7120_ = v_dNeg_7135_;
v___y_7121_ = v___x_7128_;
goto v___jp_7114_;
}
}
}
}
}
}
v___jp_7137_:
{
if (v___y_7142_ == 0)
{
v___y_7123_ = v___y_7138_;
v___y_7124_ = v___y_7139_;
v___y_7125_ = v___y_7140_;
v___y_7126_ = v___y_7141_;
v___y_7127_ = v___y_7139_;
goto v___jp_7122_;
}
else
{
v___y_7123_ = v___y_7138_;
v___y_7124_ = v___y_7139_;
v___y_7125_ = v___y_7140_;
v___y_7126_ = v___y_7141_;
v___y_7127_ = v___y_7140_;
goto v___jp_7122_;
}
}
v___jp_7143_:
{
uint8_t v___x_7150_;
v___x_7150_ = lean_uint8_dec_eq(v_resized_6922_, v___y_7147_);
if (v___x_7150_ == 0)
{
v___y_7138_ = v___y_7149_;
v___y_7139_ = v___y_7144_;
v___y_7140_ = v___y_7146_;
v___y_7141_ = v___y_7148_;
v___y_7142_ = v___y_7145_;
goto v___jp_7137_;
}
else
{
v___y_7138_ = v___y_7149_;
v___y_7139_ = v___y_7144_;
v___y_7140_ = v___y_7146_;
v___y_7141_ = v___y_7148_;
v___y_7142_ = v___y_7144_;
goto v___jp_7137_;
}
}
v___jp_7151_:
{
uint64_t v___x_7159_; uint64_t v___x_7160_; uint8_t v___x_7161_;
v___x_7159_ = 9223372036854775808ULL;
v___x_7160_ = lean_uint64_add(v___y_7158_, v___x_7159_);
v___x_7161_ = lean_uint64_dec_lt(v___x_7159_, v___x_7160_);
if (v___x_7161_ == 0)
{
v___y_7144_ = v___y_7152_;
v___y_7145_ = v___y_7153_;
v___y_7146_ = v___y_7154_;
v___y_7147_ = v___y_7156_;
v___y_7148_ = v___y_7155_;
v___y_7149_ = v___y_7157_;
goto v___jp_7143_;
}
else
{
v___y_7144_ = v___y_7152_;
v___y_7145_ = v___y_7153_;
v___y_7146_ = v___y_7154_;
v___y_7147_ = v___y_7156_;
v___y_7148_ = v___y_7155_;
v___y_7149_ = v___y_7158_;
goto v___jp_7143_;
}
}
v___jp_7162_:
{
uint64_t v___x_7170_; uint64_t v___x_7171_; uint64_t v___x_7172_; uint8_t v___x_7173_;
v___x_7170_ = 9223372036854775808ULL;
v___x_7171_ = lean_uint64_add(v_arg_6926_, v___x_7170_);
v___x_7172_ = lean_uint64_add(v___y_7169_, v___x_7170_);
v___x_7173_ = lean_uint64_dec_le(v___x_7171_, v___x_7172_);
if (v___x_7173_ == 0)
{
v___y_7152_ = v___y_7163_;
v___y_7153_ = v___y_7164_;
v___y_7154_ = v___y_7165_;
v___y_7155_ = v___y_7167_;
v___y_7156_ = v___y_7166_;
v___y_7157_ = v___y_7168_;
v___y_7158_ = v___y_7169_;
goto v___jp_7151_;
}
else
{
v___y_7152_ = v___y_7163_;
v___y_7153_ = v___y_7164_;
v___y_7154_ = v___y_7165_;
v___y_7155_ = v___y_7167_;
v___y_7156_ = v___y_7166_;
v___y_7157_ = v___y_7168_;
v___y_7158_ = v_arg_6926_;
goto v___jp_7151_;
}
}
v___jp_7174_:
{
uint64_t v___x_7182_; uint64_t v___x_7183_; uint8_t v___x_7184_;
v___x_7182_ = 9223372036854775808ULL;
v___x_7183_ = lean_uint64_add(v___y_7181_, v___x_7182_);
v___x_7184_ = lean_uint64_dec_lt(v___x_7182_, v___x_7183_);
if (v___x_7184_ == 0)
{
v___y_7163_ = v___y_7175_;
v___y_7164_ = v___y_7176_;
v___y_7165_ = v___y_7177_;
v___y_7166_ = v___y_7179_;
v___y_7167_ = v___y_7178_;
v___y_7168_ = v___y_7180_;
v___y_7169_ = v___y_7180_;
goto v___jp_7162_;
}
else
{
v___y_7163_ = v___y_7175_;
v___y_7164_ = v___y_7176_;
v___y_7165_ = v___y_7177_;
v___y_7166_ = v___y_7179_;
v___y_7167_ = v___y_7178_;
v___y_7168_ = v___y_7180_;
v___y_7169_ = v___y_7181_;
goto v___jp_7162_;
}
}
v___jp_7185_:
{
if (v___y_7187_ == 0)
{
v___y_7175_ = v___y_7188_;
v___y_7176_ = v___y_7189_;
v___y_7177_ = v___y_7191_;
v___y_7178_ = v___y_7193_;
v___y_7179_ = v___y_7192_;
v___y_7180_ = v___y_7195_;
v___y_7181_ = v___y_7194_;
goto v___jp_7174_;
}
else
{
if (v___y_7190_ == 0)
{
v___y_7175_ = v___y_7188_;
v___y_7176_ = v___y_7189_;
v___y_7177_ = v___y_7191_;
v___y_7178_ = v___y_7193_;
v___y_7179_ = v___y_7192_;
v___y_7180_ = v___y_7195_;
v___y_7181_ = v___y_7186_;
goto v___jp_7174_;
}
else
{
v___y_7175_ = v___y_7188_;
v___y_7176_ = v___y_7189_;
v___y_7177_ = v___y_7191_;
v___y_7178_ = v___y_7193_;
v___y_7179_ = v___y_7192_;
v___y_7180_ = v___y_7195_;
v___y_7181_ = v___y_7194_;
goto v___jp_7174_;
}
}
}
v___jp_7196_:
{
uint8_t v___x_7202_; uint8_t v___x_7203_;
v___x_7202_ = 2;
v___x_7203_ = lean_uint8_dec_eq(v_opKind_6919_, v___x_7202_);
if (v___x_7203_ == 0)
{
v___y_7047_ = v___y_7200_;
v___y_7048_ = v___y_7197_;
goto v___jp_7046_;
}
else
{
uint64_t v___x_7204_; uint64_t v_diff_7205_; uint64_t v___x_7206_; uint8_t v_aNeg_7207_; uint8_t v_bNeg_7208_; uint8_t v_dNeg_7209_;
v___x_7204_ = 0ULL;
v_diff_7205_ = lean_uint64_sub(v_height_6924_, v_client_6925_);
v___x_7206_ = 9223372036854775808ULL;
v_aNeg_7207_ = lean_uint64_dec_le(v___x_7206_, v_height_6924_);
v_bNeg_7208_ = lean_uint64_dec_le(v___x_7206_, v_client_6925_);
v_dNeg_7209_ = lean_uint64_dec_le(v___x_7206_, v_diff_7205_);
if (v_aNeg_7207_ == 0)
{
if (v_bNeg_7208_ == 0)
{
v___y_7175_ = v___y_7201_;
v___y_7176_ = v___x_7203_;
v___y_7177_ = v___y_7198_;
v___y_7178_ = v___y_7200_;
v___y_7179_ = v___y_7199_;
v___y_7180_ = v___x_7204_;
v___y_7181_ = v_diff_7205_;
goto v___jp_7174_;
}
else
{
if (v_dNeg_7209_ == 0)
{
v___y_7175_ = v___y_7201_;
v___y_7176_ = v___x_7203_;
v___y_7177_ = v___y_7198_;
v___y_7178_ = v___y_7200_;
v___y_7179_ = v___y_7199_;
v___y_7180_ = v___x_7204_;
v___y_7181_ = v_diff_7205_;
goto v___jp_7174_;
}
else
{
uint64_t v___x_7210_;
v___x_7210_ = 9223372036854775807ULL;
v___y_7175_ = v___y_7201_;
v___y_7176_ = v___x_7203_;
v___y_7177_ = v___y_7198_;
v___y_7178_ = v___y_7200_;
v___y_7179_ = v___y_7199_;
v___y_7180_ = v___x_7204_;
v___y_7181_ = v___x_7210_;
goto v___jp_7174_;
}
}
}
else
{
if (v_bNeg_7208_ == 0)
{
v___y_7186_ = v_diff_7205_;
v___y_7187_ = v_dNeg_7209_;
v___y_7188_ = v___y_7201_;
v___y_7189_ = v___x_7203_;
v___y_7190_ = v___y_7201_;
v___y_7191_ = v___y_7198_;
v___y_7192_ = v___y_7199_;
v___y_7193_ = v___y_7200_;
v___y_7194_ = v___x_7206_;
v___y_7195_ = v___x_7204_;
goto v___jp_7185_;
}
else
{
if (v___y_7201_ == 0)
{
v___y_7175_ = v___y_7201_;
v___y_7176_ = v___x_7203_;
v___y_7177_ = v___y_7198_;
v___y_7178_ = v___y_7200_;
v___y_7179_ = v___y_7199_;
v___y_7180_ = v___x_7204_;
v___y_7181_ = v_diff_7205_;
goto v___jp_7174_;
}
else
{
v___y_7186_ = v_diff_7205_;
v___y_7187_ = v_dNeg_7209_;
v___y_7188_ = v___y_7201_;
v___y_7189_ = v___x_7203_;
v___y_7190_ = v___y_7201_;
v___y_7191_ = v___y_7198_;
v___y_7192_ = v___y_7199_;
v___y_7193_ = v___y_7200_;
v___y_7194_ = v___x_7206_;
v___y_7195_ = v___x_7204_;
goto v___jp_7185_;
}
}
}
}
}
v___jp_7211_:
{
if (v___y_7213_ == 0)
{
v___y_7078_ = v___y_7215_;
v___y_7079_ = v___y_7214_;
v___y_7080_ = v___y_7218_;
v___y_7081_ = v___y_7216_;
goto v___jp_7077_;
}
else
{
if (v___y_7212_ == 0)
{
v___y_7078_ = v___y_7215_;
v___y_7079_ = v___y_7214_;
v___y_7080_ = v___y_7218_;
v___y_7081_ = v___y_7217_;
goto v___jp_7077_;
}
else
{
v___y_7078_ = v___y_7215_;
v___y_7079_ = v___y_7214_;
v___y_7080_ = v___y_7218_;
v___y_7081_ = v___y_7216_;
goto v___jp_7077_;
}
}
}
v___jp_7219_:
{
uint64_t v_diff_7226_; uint8_t v_aNeg_7227_; uint8_t v_bNeg_7228_; uint8_t v_dNeg_7229_;
v_diff_7226_ = lean_uint64_sub(v___y_7225_, v_client_6925_);
v_aNeg_7227_ = lean_uint64_dec_le(v___y_7222_, v___y_7225_);
v_bNeg_7228_ = lean_uint64_dec_le(v___y_7222_, v_client_6925_);
v_dNeg_7229_ = lean_uint64_dec_le(v___y_7222_, v_diff_7226_);
if (v_aNeg_7227_ == 0)
{
if (v_bNeg_7228_ == 0)
{
v___y_7078_ = v___y_7221_;
v___y_7079_ = v___y_7220_;
v___y_7080_ = v___y_7223_;
v___y_7081_ = v_diff_7226_;
goto v___jp_7077_;
}
else
{
if (v_dNeg_7229_ == 0)
{
v___y_7078_ = v___y_7221_;
v___y_7079_ = v___y_7220_;
v___y_7080_ = v___y_7223_;
v___y_7081_ = v_diff_7226_;
goto v___jp_7077_;
}
else
{
uint64_t v___x_7230_;
v___x_7230_ = 9223372036854775807ULL;
v___y_7078_ = v___y_7221_;
v___y_7079_ = v___y_7220_;
v___y_7080_ = v___y_7223_;
v___y_7081_ = v___x_7230_;
goto v___jp_7077_;
}
}
}
else
{
if (v_bNeg_7228_ == 0)
{
v___y_7212_ = v___y_7224_;
v___y_7213_ = v_dNeg_7229_;
v___y_7214_ = v___y_7220_;
v___y_7215_ = v___y_7221_;
v___y_7216_ = v___y_7222_;
v___y_7217_ = v_diff_7226_;
v___y_7218_ = v___y_7223_;
goto v___jp_7211_;
}
else
{
if (v___y_7224_ == 0)
{
v___y_7078_ = v___y_7221_;
v___y_7079_ = v___y_7220_;
v___y_7080_ = v___y_7223_;
v___y_7081_ = v_diff_7226_;
goto v___jp_7077_;
}
else
{
v___y_7212_ = v___y_7224_;
v___y_7213_ = v_dNeg_7229_;
v___y_7214_ = v___y_7220_;
v___y_7215_ = v___y_7221_;
v___y_7216_ = v___y_7222_;
v___y_7217_ = v_diff_7226_;
v___y_7218_ = v___y_7223_;
goto v___jp_7211_;
}
}
}
}
v___jp_7231_:
{
uint64_t v___x_7237_; uint64_t v___x_7238_; uint64_t v___x_7239_; uint8_t v___x_7240_;
v___x_7237_ = 9223372036854775808ULL;
v___x_7238_ = lean_uint64_add(v___y_7236_, v___x_7237_);
v___x_7239_ = lean_uint64_add(v_curTop_6923_, v___x_7237_);
v___x_7240_ = lean_uint64_dec_lt(v___x_7238_, v___x_7239_);
if (v___x_7240_ == 0)
{
uint64_t v_diff_7241_; uint8_t v_aNeg_7242_; uint8_t v_bNeg_7243_; uint8_t v_dNeg_7244_;
v_diff_7241_ = lean_uint64_sub(v_height_6924_, v___y_7236_);
v_aNeg_7242_ = lean_uint64_dec_le(v___x_7237_, v_height_6924_);
v_bNeg_7243_ = lean_uint64_dec_le(v___x_7237_, v___y_7236_);
v_dNeg_7244_ = lean_uint64_dec_le(v___x_7237_, v_diff_7241_);
if (v_aNeg_7242_ == 0)
{
if (v_bNeg_7243_ == 0)
{
v___y_7220_ = v___y_7234_;
v___y_7221_ = v___y_7233_;
v___y_7222_ = v___x_7237_;
v___y_7223_ = v___y_7235_;
v___y_7224_ = v___x_7240_;
v___y_7225_ = v_diff_7241_;
goto v___jp_7219_;
}
else
{
if (v_dNeg_7244_ == 0)
{
v___y_7220_ = v___y_7234_;
v___y_7221_ = v___y_7233_;
v___y_7222_ = v___x_7237_;
v___y_7223_ = v___y_7235_;
v___y_7224_ = v___x_7240_;
v___y_7225_ = v_diff_7241_;
goto v___jp_7219_;
}
else
{
uint64_t v___x_7245_;
v___x_7245_ = 9223372036854775807ULL;
v___y_7220_ = v___y_7234_;
v___y_7221_ = v___y_7233_;
v___y_7222_ = v___x_7237_;
v___y_7223_ = v___y_7235_;
v___y_7224_ = v___x_7240_;
v___y_7225_ = v___x_7245_;
goto v___jp_7219_;
}
}
}
else
{
if (v_bNeg_7243_ == 0)
{
if (v_dNeg_7244_ == 0)
{
v___y_7220_ = v___y_7234_;
v___y_7221_ = v___y_7233_;
v___y_7222_ = v___x_7237_;
v___y_7223_ = v___y_7235_;
v___y_7224_ = v___x_7240_;
v___y_7225_ = v___x_7237_;
goto v___jp_7219_;
}
else
{
v___y_7220_ = v___y_7234_;
v___y_7221_ = v___y_7233_;
v___y_7222_ = v___x_7237_;
v___y_7223_ = v___y_7235_;
v___y_7224_ = v___x_7240_;
v___y_7225_ = v_diff_7241_;
goto v___jp_7219_;
}
}
else
{
v___y_7220_ = v___y_7234_;
v___y_7221_ = v___y_7233_;
v___y_7222_ = v___x_7237_;
v___y_7223_ = v___y_7235_;
v___y_7224_ = v___x_7240_;
v___y_7225_ = v_diff_7241_;
goto v___jp_7219_;
}
}
}
else
{
v___y_7047_ = v___y_7235_;
v___y_7048_ = v___y_7232_;
goto v___jp_7046_;
}
}
v___jp_7246_:
{
uint64_t v___x_7253_; uint64_t v___x_7254_; uint8_t v___x_7255_;
v___x_7253_ = 9223372036854775808ULL;
v___x_7254_ = lean_uint64_add(v___y_7252_, v___x_7253_);
v___x_7255_ = lean_uint64_dec_lt(v___x_7253_, v___x_7254_);
if (v___x_7255_ == 0)
{
v___y_7232_ = v___y_7249_;
v___y_7233_ = v___y_7248_;
v___y_7234_ = v___y_7247_;
v___y_7235_ = v___y_7250_;
v___y_7236_ = v___y_7251_;
goto v___jp_7231_;
}
else
{
v___y_7232_ = v___y_7249_;
v___y_7233_ = v___y_7248_;
v___y_7234_ = v___y_7247_;
v___y_7235_ = v___y_7250_;
v___y_7236_ = v___y_7252_;
goto v___jp_7231_;
}
}
v___jp_7256_:
{
uint64_t v___x_7263_; uint64_t v___x_7264_; uint64_t v___x_7265_; uint8_t v___x_7266_;
v___x_7263_ = 9223372036854775808ULL;
v___x_7264_ = lean_uint64_add(v_arg_6926_, v___x_7263_);
v___x_7265_ = lean_uint64_add(v___y_7262_, v___x_7263_);
v___x_7266_ = lean_uint64_dec_le(v___x_7264_, v___x_7265_);
if (v___x_7266_ == 0)
{
v___y_7247_ = v___y_7259_;
v___y_7248_ = v___y_7258_;
v___y_7249_ = v___y_7257_;
v___y_7250_ = v___y_7261_;
v___y_7251_ = v___y_7260_;
v___y_7252_ = v___y_7262_;
goto v___jp_7246_;
}
else
{
v___y_7247_ = v___y_7259_;
v___y_7248_ = v___y_7258_;
v___y_7249_ = v___y_7257_;
v___y_7250_ = v___y_7261_;
v___y_7251_ = v___y_7260_;
v___y_7252_ = v_arg_6926_;
goto v___jp_7246_;
}
}
v___jp_7267_:
{
uint64_t v___x_7274_; uint64_t v___x_7275_; uint8_t v___x_7276_;
v___x_7274_ = 9223372036854775808ULL;
v___x_7275_ = lean_uint64_add(v___y_7273_, v___x_7274_);
v___x_7276_ = lean_uint64_dec_lt(v___x_7274_, v___x_7275_);
if (v___x_7276_ == 0)
{
v___y_7257_ = v___y_7270_;
v___y_7258_ = v___y_7269_;
v___y_7259_ = v___y_7268_;
v___y_7260_ = v___y_7272_;
v___y_7261_ = v___y_7271_;
v___y_7262_ = v___y_7272_;
goto v___jp_7256_;
}
else
{
v___y_7257_ = v___y_7270_;
v___y_7258_ = v___y_7269_;
v___y_7259_ = v___y_7268_;
v___y_7260_ = v___y_7272_;
v___y_7261_ = v___y_7271_;
v___y_7262_ = v___y_7273_;
goto v___jp_7256_;
}
}
v___jp_7277_:
{
if (v___y_7286_ == 0)
{
v___y_7268_ = v___y_7282_;
v___y_7269_ = v___y_7281_;
v___y_7270_ = v___y_7280_;
v___y_7271_ = v___y_7284_;
v___y_7272_ = v___y_7283_;
v___y_7273_ = v___y_7285_;
goto v___jp_7267_;
}
else
{
if (v___y_7278_ == 0)
{
v___y_7268_ = v___y_7282_;
v___y_7269_ = v___y_7281_;
v___y_7270_ = v___y_7280_;
v___y_7271_ = v___y_7284_;
v___y_7272_ = v___y_7283_;
v___y_7273_ = v___y_7279_;
goto v___jp_7267_;
}
else
{
v___y_7268_ = v___y_7282_;
v___y_7269_ = v___y_7281_;
v___y_7270_ = v___y_7280_;
v___y_7271_ = v___y_7284_;
v___y_7272_ = v___y_7283_;
v___y_7273_ = v___y_7285_;
goto v___jp_7267_;
}
}
}
v___jp_7287_:
{
uint64_t v___x_7292_; uint64_t v_diff_7293_; uint64_t v___x_7294_; uint8_t v_aNeg_7295_; uint8_t v_bNeg_7296_; uint8_t v_dNeg_7297_;
v___x_7292_ = 0ULL;
v_diff_7293_ = lean_uint64_sub(v_height_6924_, v_client_6925_);
v___x_7294_ = 9223372036854775808ULL;
v_aNeg_7295_ = lean_uint64_dec_le(v___x_7294_, v_height_6924_);
v_bNeg_7296_ = lean_uint64_dec_le(v___x_7294_, v_client_6925_);
v_dNeg_7297_ = lean_uint64_dec_le(v___x_7294_, v_diff_7293_);
if (v_aNeg_7295_ == 0)
{
if (v_bNeg_7296_ == 0)
{
v___y_7268_ = v___y_7290_;
v___y_7269_ = v___y_7289_;
v___y_7270_ = v___y_7288_;
v___y_7271_ = v___y_7291_;
v___y_7272_ = v___x_7292_;
v___y_7273_ = v_diff_7293_;
goto v___jp_7267_;
}
else
{
if (v_dNeg_7297_ == 0)
{
v___y_7268_ = v___y_7290_;
v___y_7269_ = v___y_7289_;
v___y_7270_ = v___y_7288_;
v___y_7271_ = v___y_7291_;
v___y_7272_ = v___x_7292_;
v___y_7273_ = v_diff_7293_;
goto v___jp_7267_;
}
else
{
uint64_t v___x_7298_;
v___x_7298_ = 9223372036854775807ULL;
v___y_7268_ = v___y_7290_;
v___y_7269_ = v___y_7289_;
v___y_7270_ = v___y_7288_;
v___y_7271_ = v___y_7291_;
v___y_7272_ = v___x_7292_;
v___y_7273_ = v___x_7298_;
goto v___jp_7267_;
}
}
}
else
{
if (v_bNeg_7296_ == 0)
{
v___y_7278_ = v___y_7288_;
v___y_7279_ = v_diff_7293_;
v___y_7280_ = v___y_7288_;
v___y_7281_ = v___y_7289_;
v___y_7282_ = v___y_7290_;
v___y_7283_ = v___x_7292_;
v___y_7284_ = v___y_7291_;
v___y_7285_ = v___x_7294_;
v___y_7286_ = v_dNeg_7297_;
goto v___jp_7277_;
}
else
{
if (v___y_7288_ == 0)
{
v___y_7268_ = v___y_7290_;
v___y_7269_ = v___y_7289_;
v___y_7270_ = v___y_7288_;
v___y_7271_ = v___y_7291_;
v___y_7272_ = v___x_7292_;
v___y_7273_ = v_diff_7293_;
goto v___jp_7267_;
}
else
{
v___y_7278_ = v___y_7288_;
v___y_7279_ = v_diff_7293_;
v___y_7280_ = v___y_7288_;
v___y_7281_ = v___y_7289_;
v___y_7282_ = v___y_7290_;
v___y_7283_ = v___x_7292_;
v___y_7284_ = v___y_7291_;
v___y_7285_ = v___x_7294_;
v___y_7286_ = v_dNeg_7297_;
goto v___jp_7277_;
}
}
}
}
v___jp_7299_:
{
uint8_t v___x_7303_; uint8_t v___x_7304_;
v___x_7303_ = 3;
v___x_7304_ = lean_uint8_dec_le(v_opKind_6919_, v___x_7303_);
if (v___x_7304_ == 0)
{
uint32_t v___x_7305_; uint32_t v_lo32Err_7306_; uint64_t v___x_7307_; uint64_t v___x_7308_; uint64_t v___x_7309_; uint64_t v___x_7310_; uint64_t v___x_7311_;
v___x_7305_ = 2;
v_lo32Err_7306_ = lean_uint32_lor(v___x_7305_, v___y_7300_);
v___x_7307_ = lean_uint32_to_uint64(v_lo32Err_7306_);
v___x_7308_ = lean_uint32_to_uint64(v___y_7301_);
v___x_7309_ = 32ULL;
v___x_7310_ = lean_uint64_shift_left(v___x_7308_, v___x_7309_);
v___x_7311_ = lean_uint64_lor(v___x_7307_, v___x_7310_);
return v___x_7311_;
}
else
{
if (v___y_7302_ == 0)
{
uint32_t v___x_7312_; uint32_t v_lo32Dom_7313_; uint64_t v___x_7314_; uint64_t v___x_7315_; uint64_t v___x_7316_; uint64_t v___x_7317_; uint64_t v___x_7318_;
v___x_7312_ = 3;
v_lo32Dom_7313_ = lean_uint32_lor(v___x_7312_, v___y_7300_);
v___x_7314_ = lean_uint32_to_uint64(v_lo32Dom_7313_);
v___x_7315_ = lean_uint32_to_uint64(v___y_7301_);
v___x_7316_ = 32ULL;
v___x_7317_ = lean_uint64_shift_left(v___x_7315_, v___x_7316_);
v___x_7318_ = lean_uint64_lor(v___x_7314_, v___x_7317_);
return v___x_7318_;
}
else
{
uint8_t v___x_7319_; uint8_t v___x_7320_; uint8_t v_pinBool_7321_; uint8_t v___x_7322_; uint8_t v___x_7323_;
v___x_7319_ = 0;
v___x_7320_ = 1;
v_pinBool_7321_ = lean_uint8_dec_eq(v_pinned_6920_, v___x_7320_);
v___x_7322_ = 0;
v___x_7323_ = lean_uint8_dec_eq(v_opKind_6919_, v___x_7322_);
if (v___x_7323_ == 0)
{
uint8_t v___x_7324_;
v___x_7324_ = lean_uint8_dec_eq(v_opKind_6919_, v___x_7320_);
if (v___x_7324_ == 0)
{
uint8_t v___x_7325_; uint8_t v___x_7326_;
v___x_7325_ = 2;
v___x_7326_ = lean_uint8_dec_eq(v_opKind_6919_, v___x_7325_);
if (v___x_7326_ == 0)
{
v___y_7197_ = v___y_7302_;
v___y_7198_ = v_pinBool_7321_;
v___y_7199_ = v___x_7320_;
v___y_7200_ = v___x_7319_;
v___y_7201_ = v___x_7323_;
goto v___jp_7196_;
}
else
{
uint8_t v___x_7327_;
v___x_7327_ = lean_uint8_dec_eq(v_intent_6921_, v___x_7320_);
if (v___x_7327_ == 0)
{
v___y_7197_ = v___y_7302_;
v___y_7198_ = v_pinBool_7321_;
v___y_7199_ = v___x_7320_;
v___y_7200_ = v___x_7319_;
v___y_7201_ = v___x_7327_;
goto v___jp_7196_;
}
else
{
v___y_7288_ = v___x_7323_;
v___y_7289_ = v___y_7302_;
v___y_7290_ = v_pinBool_7321_;
v___y_7291_ = v___x_7319_;
goto v___jp_7287_;
}
}
}
else
{
v___y_7288_ = v___x_7323_;
v___y_7289_ = v___y_7302_;
v___y_7290_ = v_pinBool_7321_;
v___y_7291_ = v___x_7319_;
goto v___jp_7287_;
}
}
else
{
v___y_7047_ = v___x_7319_;
v___y_7048_ = v_pinBool_7321_;
goto v___jp_7046_;
}
}
}
}
v___jp_7328_:
{
uint64_t v___x_7331_; uint8_t v___x_7332_;
v___x_7331_ = 1073741823ULL;
v___x_7332_ = lean_uint64_dec_le(v_arg_6926_, v___x_7331_);
if (v___x_7332_ == 0)
{
uint64_t v___x_7333_; uint8_t v___x_7334_;
v___x_7333_ = 18446744072635809792ULL;
v___x_7334_ = lean_uint64_dec_le(v___x_7333_, v_arg_6926_);
v___y_7300_ = v___y_7329_;
v___y_7301_ = v___y_7330_;
v___y_7302_ = v___x_7334_;
goto v___jp_7299_;
}
else
{
v___y_7300_ = v___y_7329_;
v___y_7301_ = v___y_7330_;
v___y_7302_ = v___x_7332_;
goto v___jp_7299_;
}
}
v___jp_7335_:
{
uint64_t v___x_7338_; uint8_t v___x_7339_;
v___x_7338_ = 1073741823ULL;
v___x_7339_ = lean_uint64_dec_le(v_client_6925_, v___x_7338_);
if (v___x_7339_ == 0)
{
uint64_t v___x_7340_; uint8_t v___x_7341_;
v___x_7340_ = 18446744072635809792ULL;
v___x_7341_ = lean_uint64_dec_le(v___x_7340_, v_client_6925_);
if (v___x_7341_ == 0)
{
v___y_7300_ = v___y_7336_;
v___y_7301_ = v___y_7337_;
v___y_7302_ = v___x_7341_;
goto v___jp_7299_;
}
else
{
v___y_7329_ = v___y_7336_;
v___y_7330_ = v___y_7337_;
goto v___jp_7328_;
}
}
else
{
v___y_7329_ = v___y_7336_;
v___y_7330_ = v___y_7337_;
goto v___jp_7328_;
}
}
v___jp_7342_:
{
uint64_t v___x_7345_; uint8_t v___x_7346_;
v___x_7345_ = 1073741823ULL;
v___x_7346_ = lean_uint64_dec_le(v_height_6924_, v___x_7345_);
if (v___x_7346_ == 0)
{
uint64_t v___x_7347_; uint8_t v___x_7348_;
v___x_7347_ = 18446744072635809792ULL;
v___x_7348_ = lean_uint64_dec_le(v___x_7347_, v_height_6924_);
if (v___x_7348_ == 0)
{
v___y_7300_ = v___y_7343_;
v___y_7301_ = v___y_7344_;
v___y_7302_ = v___x_7348_;
goto v___jp_7299_;
}
else
{
v___y_7336_ = v___y_7343_;
v___y_7337_ = v___y_7344_;
goto v___jp_7335_;
}
}
else
{
v___y_7336_ = v___y_7343_;
v___y_7337_ = v___y_7344_;
goto v___jp_7335_;
}
}
v___jp_7349_:
{
uint64_t v___x_7352_; uint8_t v___x_7353_;
v___x_7352_ = 1073741823ULL;
v___x_7353_ = lean_uint64_dec_le(v_curTop_6923_, v___x_7352_);
if (v___x_7353_ == 0)
{
uint64_t v___x_7354_; uint8_t v___x_7355_;
v___x_7354_ = 18446744072635809792ULL;
v___x_7355_ = lean_uint64_dec_le(v___x_7354_, v_curTop_6923_);
if (v___x_7355_ == 0)
{
v___y_7300_ = v___y_7350_;
v___y_7301_ = v___y_7351_;
v___y_7302_ = v___x_7355_;
goto v___jp_7299_;
}
else
{
v___y_7343_ = v___y_7350_;
v___y_7344_ = v___y_7351_;
goto v___jp_7342_;
}
}
else
{
v___y_7343_ = v___y_7350_;
v___y_7344_ = v___y_7351_;
goto v___jp_7342_;
}
}
v___jp_7356_:
{
uint64_t v___x_7359_; uint8_t v___x_7360_;
v___x_7359_ = 4294967295ULL;
v___x_7360_ = lean_uint64_dec_le(v___y_7358_, v___x_7359_);
if (v___x_7360_ == 0)
{
uint32_t v___x_7361_;
v___x_7361_ = 4294967295;
v___y_7350_ = v___y_7357_;
v___y_7351_ = v___x_7361_;
goto v___jp_7349_;
}
else
{
uint32_t v___x_7362_;
v___x_7362_ = lean_uint64_to_uint32(v___y_7358_);
v___y_7350_ = v___y_7357_;
v___y_7351_ = v___x_7362_;
goto v___jp_7349_;
}
}
v___jp_7363_:
{
uint64_t v___x_7365_; uint64_t v___x_7366_; uint8_t v___x_7367_;
v___x_7365_ = 9223372036854775808ULL;
v___x_7366_ = lean_uint64_add(v_curTop_6923_, v___x_7365_);
v___x_7367_ = lean_uint64_dec_lt(v___x_7365_, v___x_7366_);
if (v___x_7367_ == 0)
{
uint64_t v___x_7368_;
v___x_7368_ = 0ULL;
v___y_7357_ = v___y_7364_;
v___y_7358_ = v___x_7368_;
goto v___jp_7356_;
}
else
{
v___y_7357_ = v___y_7364_;
v___y_7358_ = v_curTop_6923_;
goto v___jp_7356_;
}
}
}
}

LEAN_EXPORT uint64_t orb_wire_scroll_slice_step(uint64_t v_inPtr_7391_, uint64_t v_inLen_7392_, uint64_t v_outPtr_7393_, uint64_t v_outCap_7394_, uint8_t v_is32Bit_7395_, uint8_t v_opKind_7396_, uint8_t v_pinned_7397_, uint8_t v_intent_7398_, uint8_t v_resized_7399_, uint64_t v_curTop_7400_, uint64_t v_height_7401_, uint64_t v_client_7402_, uint64_t v_arg_7403_){
_start:
{
uint64_t v___x_7404_; uint64_t v___y_7406_; uint32_t v___y_7407_; uint8_t v___y_7416_; uint64_t v___y_7417_; uint64_t v___y_7421_; uint8_t v___y_7422_; uint64_t v___y_7423_; uint64_t v___y_7428_; uint8_t v___y_7429_; uint64_t v___y_7430_; uint64_t v___y_7436_; uint8_t v___y_7437_; uint64_t v___y_7438_; uint8_t v___y_7443_; uint64_t v___y_7444_; uint8_t v___y_7445_; uint64_t v___y_7446_; uint8_t v___y_7447_; uint64_t v___y_7448_; uint8_t v___y_7450_; uint8_t v___y_7451_; uint8_t v___y_7460_; uint64_t v___y_7461_; uint64_t v___y_7462_; uint8_t v___y_7467_; uint64_t v___y_7468_; uint64_t v___y_7469_; uint64_t v___y_7474_; uint64_t v___y_7475_; uint8_t v___y_7476_; uint64_t v___y_7477_; uint64_t v___y_7483_; uint8_t v___y_7484_; uint64_t v___y_7485_; uint64_t v___y_7486_; uint64_t v___y_7491_; uint8_t v___y_7492_; uint64_t v___y_7493_; uint8_t v___y_7494_; uint64_t v___y_7495_; uint64_t v___y_7496_; uint8_t v___y_7497_; uint8_t v___y_7499_; uint8_t v___y_7500_; uint64_t v___y_7501_; uint64_t v___y_7510_; uint8_t v___y_7511_; uint64_t v___y_7512_; uint8_t v___y_7517_; uint64_t v___y_7518_; uint64_t v___y_7519_; uint64_t v___y_7520_; uint8_t v___y_7521_; uint8_t v___y_7522_; uint8_t v___y_7524_; uint8_t v___y_7525_; uint8_t v___y_7526_; uint8_t v___y_7555_; uint8_t v___y_7556_; uint8_t v___y_7557_; uint8_t v___y_7558_; uint64_t v___y_7559_; uint8_t v___y_7565_; uint64_t v___y_7566_; uint8_t v___y_7567_; uint8_t v___y_7568_; uint8_t v___y_7569_; uint8_t v___y_7570_; uint64_t v___y_7571_; uint8_t v___y_7572_; uint8_t v___y_7574_; uint8_t v___y_7575_; uint8_t v___y_7576_; uint8_t v___y_7577_; uint64_t v___y_7578_; uint8_t v___y_7586_; uint64_t v___y_7587_; uint8_t v___y_7588_; uint8_t v___y_7589_; uint64_t v___y_7590_; uint8_t v___y_7591_; uint8_t v___y_7592_; uint8_t v___y_7593_; uint8_t v___y_7595_; uint8_t v___y_7596_; uint8_t v___y_7597_; uint64_t v___y_7598_; uint8_t v___y_7599_; uint8_t v___y_7600_; uint8_t v___y_7611_; uint8_t v___y_7612_; uint8_t v___y_7613_; uint8_t v___y_7614_; uint64_t v___y_7615_; uint8_t v___y_7616_; uint8_t v___y_7618_; uint8_t v___y_7619_; uint8_t v___y_7620_; uint8_t v___y_7621_; uint8_t v___y_7622_; uint8_t v___y_7623_; uint64_t v___y_7624_; uint8_t v___y_7627_; uint64_t v___y_7628_; uint8_t v___y_7629_; uint8_t v___y_7630_; uint8_t v___y_7631_; uint8_t v___y_7632_; uint8_t v___y_7633_; uint64_t v___y_7634_; uint8_t v___y_7639_; uint64_t v___y_7640_; uint8_t v___y_7641_; uint8_t v___y_7642_; uint8_t v___y_7643_; uint8_t v___y_7644_; uint8_t v___y_7645_; uint64_t v___y_7646_; uint8_t v___y_7652_; uint64_t v___y_7653_; uint8_t v___y_7654_; uint8_t v___y_7655_; uint8_t v___y_7656_; uint8_t v___y_7657_; uint8_t v___y_7658_; uint64_t v___y_7659_; uint8_t v___y_7664_; uint64_t v___y_7665_; uint8_t v___y_7666_; uint8_t v___y_7667_; uint8_t v___y_7668_; uint8_t v___y_7669_; uint8_t v___y_7670_; uint64_t v___y_7671_; uint8_t v___y_7672_; uint8_t v___y_7673_; uint64_t v___y_7674_; uint8_t v___y_7676_; uint8_t v___y_7677_; uint8_t v___y_7678_; uint8_t v___y_7679_; uint8_t v___y_7680_; uint8_t v___y_7681_; uint8_t v___y_7692_; uint8_t v___y_7693_; uint8_t v___y_7694_; uint8_t v___y_7695_; uint64_t v___y_7696_; uint64_t v___y_7702_; uint8_t v___y_7703_; uint8_t v___y_7704_; uint64_t v___y_7705_; uint8_t v___y_7706_; uint8_t v___y_7707_; uint8_t v___y_7708_; uint8_t v___y_7709_; uint8_t v___y_7711_; uint8_t v___y_7712_; uint8_t v___y_7713_; uint64_t v___y_7714_; uint8_t v___y_7715_; uint8_t v___y_7716_; uint64_t v___y_7717_; uint8_t v___y_7724_; uint8_t v___y_7725_; uint8_t v___y_7726_; uint8_t v___y_7727_; uint8_t v___y_7728_; uint64_t v___y_7729_; uint8_t v___y_7740_; uint64_t v___y_7741_; uint8_t v___y_7742_; uint8_t v___y_7743_; uint8_t v___y_7744_; uint8_t v___y_7745_; uint64_t v___y_7746_; uint8_t v___y_7751_; uint64_t v___y_7752_; uint8_t v___y_7753_; uint8_t v___y_7754_; uint8_t v___y_7755_; uint8_t v___y_7756_; uint64_t v___y_7757_; uint8_t v___y_7763_; uint64_t v___y_7764_; uint8_t v___y_7765_; uint8_t v___y_7766_; uint8_t v___y_7767_; uint8_t v___y_7768_; uint64_t v___y_7769_; uint8_t v___y_7774_; uint8_t v___y_7775_; uint64_t v___y_7776_; uint64_t v___y_7777_; uint8_t v___y_7778_; uint64_t v___y_7779_; uint8_t v___y_7780_; uint8_t v___y_7781_; uint8_t v___y_7782_; uint8_t v___y_7783_; uint8_t v___y_7785_; uint8_t v___y_7786_; uint8_t v___y_7787_; uint8_t v___y_7788_; uint8_t v___y_7789_; uint8_t v___y_7798_; uint32_t v___y_7799_; uint8_t v___y_7800_; uint32_t v___y_7801_; uint8_t v___y_7802_; uint8_t v___y_7825_; uint32_t v___y_7826_; uint8_t v___y_7827_; uint32_t v___y_7828_; uint8_t v___y_7834_; uint32_t v___y_7835_; uint8_t v___y_7836_; uint32_t v___y_7837_; uint8_t v___y_7843_; uint32_t v___y_7844_; uint8_t v___y_7845_; uint32_t v___y_7846_; uint8_t v___y_7852_; uint32_t v___y_7853_; uint8_t v___y_7854_; uint32_t v___y_7855_; uint8_t v___y_7861_; uint32_t v___y_7862_; uint8_t v___y_7863_; uint64_t v___y_7864_; uint8_t v___y_7870_; uint8_t v___y_7871_; uint32_t v___y_7872_; uint8_t v___y_7878_; uint32_t v___y_7879_; uint32_t v___y_7880_; uint8_t v___y_7895_; uint32_t v___y_7896_; uint64_t v___y_7897_; uint8_t v___y_7903_; uint32_t v___y_7904_; uint8_t v___y_7910_; uint8_t v___x_7925_; uint8_t v___x_7926_;
v___x_7404_ = 32ULL;
v___x_7925_ = 1;
v___x_7926_ = lean_uint8_dec_le(v_is32Bit_7395_, v___x_7925_);
if (v___x_7926_ == 0)
{
uint8_t v___x_7927_;
v___x_7927_ = 6;
v___y_7910_ = v___x_7927_;
goto v___jp_7909_;
}
else
{
uint64_t v___x_7928_; uint8_t v___x_7929_; uint8_t v___y_7936_; uint8_t v___y_7939_; uint8_t v___y_7958_; uint8_t v___y_7975_;
v___x_7928_ = 0ULL;
v___x_7929_ = lean_uint64_dec_eq(v_inLen_7392_, v___x_7928_);
if (v___x_7929_ == 0)
{
uint8_t v___x_7979_;
v___x_7979_ = lean_uint64_dec_eq(v_inPtr_7391_, v___x_7928_);
if (v___x_7979_ == 0)
{
v___y_7975_ = v___x_7926_;
goto v___jp_7974_;
}
else
{
uint8_t v___x_7980_;
v___x_7980_ = 7;
v___y_7910_ = v___x_7980_;
goto v___jp_7909_;
}
}
else
{
v___y_7975_ = v___x_7926_;
goto v___jp_7974_;
}
v___jp_7930_:
{
if (v___x_7929_ == 0)
{
uint8_t v___x_7931_;
v___x_7931_ = lean_uint64_dec_eq(v_outCap_7394_, v___x_7928_);
if (v___x_7931_ == 0)
{
uint8_t v___x_7932_;
v___x_7932_ = lean_uint64_dec_le(v_inLen_7392_, v_outPtr_7393_);
if (v___x_7932_ == 0)
{
goto v___jp_7919_;
}
else
{
uint64_t v___x_7933_; uint8_t v___x_7934_;
v___x_7933_ = lean_uint64_sub(v_outPtr_7393_, v_inLen_7392_);
v___x_7934_ = lean_uint64_dec_le(v_inPtr_7391_, v___x_7933_);
if (v___x_7934_ == 0)
{
goto v___jp_7919_;
}
else
{
goto v___jp_7915_;
}
}
}
else
{
goto v___jp_7915_;
}
}
else
{
goto v___jp_7915_;
}
}
v___jp_7935_:
{
if (v___y_7936_ == 0)
{
uint8_t v___x_7937_;
v___x_7937_ = 8;
v___y_7910_ = v___x_7937_;
goto v___jp_7909_;
}
else
{
goto v___jp_7930_;
}
}
v___jp_7938_:
{
if (v___y_7939_ == 0)
{
uint8_t v___x_7940_;
v___x_7940_ = 8;
v___y_7910_ = v___x_7940_;
goto v___jp_7909_;
}
else
{
uint8_t v___x_7941_;
v___x_7941_ = lean_uint8_dec_eq(v_is32Bit_7395_, v___x_7925_);
if (v___x_7941_ == 0)
{
uint8_t v___x_7942_;
v___x_7942_ = lean_uint64_dec_eq(v_outPtr_7393_, v___x_7928_);
if (v___x_7942_ == 0)
{
uint8_t v___x_7943_;
v___x_7943_ = lean_uint64_dec_eq(v_outCap_7394_, v___x_7928_);
if (v___x_7943_ == 0)
{
uint64_t v___x_7944_; uint64_t v___x_7945_; uint64_t v___x_7946_; uint64_t v___x_7947_; uint8_t v___x_7948_;
v___x_7944_ = 1ULL;
v___x_7945_ = lean_uint64_sub(v_outPtr_7393_, v___x_7944_);
v___x_7946_ = 18446744073709551615ULL;
v___x_7947_ = lean_uint64_sub(v___x_7946_, v_outCap_7394_);
v___x_7948_ = lean_uint64_dec_le(v___x_7945_, v___x_7947_);
v___y_7936_ = v___x_7948_;
goto v___jp_7935_;
}
else
{
goto v___jp_7930_;
}
}
else
{
goto v___jp_7930_;
}
}
else
{
uint64_t v___x_7949_; uint8_t v___x_7950_;
v___x_7949_ = 4294967295ULL;
v___x_7950_ = lean_uint64_dec_le(v_outPtr_7393_, v___x_7949_);
if (v___x_7950_ == 0)
{
uint8_t v___x_7951_;
v___x_7951_ = 8;
v___y_7910_ = v___x_7951_;
goto v___jp_7909_;
}
else
{
uint8_t v___x_7952_;
v___x_7952_ = lean_uint64_dec_le(v_outCap_7394_, v___x_7949_);
if (v___x_7952_ == 0)
{
uint8_t v___x_7953_;
v___x_7953_ = 8;
v___y_7910_ = v___x_7953_;
goto v___jp_7909_;
}
else
{
uint64_t v___x_7954_; uint64_t v___x_7955_; uint8_t v___x_7956_;
v___x_7954_ = lean_uint64_add(v_outPtr_7393_, v_outCap_7394_);
v___x_7955_ = 4294967296ULL;
v___x_7956_ = lean_uint64_dec_le(v___x_7954_, v___x_7955_);
v___y_7936_ = v___x_7956_;
goto v___jp_7935_;
}
}
}
}
}
v___jp_7957_:
{
uint8_t v___x_7959_;
v___x_7959_ = lean_uint8_dec_eq(v_is32Bit_7395_, v___x_7925_);
if (v___x_7959_ == 0)
{
uint8_t v___x_7960_;
v___x_7960_ = lean_uint64_dec_eq(v_inPtr_7391_, v___x_7928_);
if (v___x_7960_ == 0)
{
if (v___x_7929_ == 0)
{
uint64_t v___x_7961_; uint64_t v___x_7962_; uint64_t v___x_7963_; uint64_t v___x_7964_; uint8_t v___x_7965_;
v___x_7961_ = 1ULL;
v___x_7962_ = lean_uint64_sub(v_inPtr_7391_, v___x_7961_);
v___x_7963_ = 18446744073709551615ULL;
v___x_7964_ = lean_uint64_sub(v___x_7963_, v_inLen_7392_);
v___x_7965_ = lean_uint64_dec_le(v___x_7962_, v___x_7964_);
v___y_7939_ = v___x_7965_;
goto v___jp_7938_;
}
else
{
v___y_7939_ = v___y_7958_;
goto v___jp_7938_;
}
}
else
{
v___y_7939_ = v___y_7958_;
goto v___jp_7938_;
}
}
else
{
uint64_t v___x_7966_; uint8_t v___x_7967_;
v___x_7966_ = 4294967295ULL;
v___x_7967_ = lean_uint64_dec_le(v_inPtr_7391_, v___x_7966_);
if (v___x_7967_ == 0)
{
uint8_t v___x_7968_;
v___x_7968_ = 8;
v___y_7910_ = v___x_7968_;
goto v___jp_7909_;
}
else
{
uint8_t v___x_7969_;
v___x_7969_ = lean_uint64_dec_le(v_inLen_7392_, v___x_7966_);
if (v___x_7969_ == 0)
{
uint8_t v___x_7970_;
v___x_7970_ = 8;
v___y_7910_ = v___x_7970_;
goto v___jp_7909_;
}
else
{
uint64_t v___x_7971_; uint64_t v___x_7972_; uint8_t v___x_7973_;
v___x_7971_ = lean_uint64_add(v_inPtr_7391_, v_inLen_7392_);
v___x_7972_ = 4294967296ULL;
v___x_7973_ = lean_uint64_dec_le(v___x_7971_, v___x_7972_);
v___y_7939_ = v___x_7973_;
goto v___jp_7938_;
}
}
}
}
v___jp_7974_:
{
uint8_t v___x_7976_;
v___x_7976_ = lean_uint64_dec_eq(v_outCap_7394_, v___x_7928_);
if (v___x_7976_ == 0)
{
uint8_t v___x_7977_;
v___x_7977_ = lean_uint64_dec_eq(v_outPtr_7393_, v___x_7928_);
if (v___x_7977_ == 0)
{
v___y_7958_ = v___y_7975_;
goto v___jp_7957_;
}
else
{
uint8_t v___x_7978_;
v___x_7978_ = 7;
v___y_7910_ = v___x_7978_;
goto v___jp_7909_;
}
}
else
{
v___y_7958_ = v___x_7926_;
goto v___jp_7957_;
}
}
}
v___jp_7405_:
{
uint32_t v___x_7408_; uint32_t v_lo32_7409_; uint32_t v_hi32_7410_; uint64_t v___x_7411_; uint64_t v___x_7412_; uint64_t v___x_7413_; uint64_t v___x_7414_;
v___x_7408_ = 257;
v_lo32_7409_ = lean_uint32_lor(v___x_7408_, v___y_7407_);
v_hi32_7410_ = lean_uint64_to_uint32(v___y_7406_);
v___x_7411_ = lean_uint32_to_uint64(v_lo32_7409_);
v___x_7412_ = lean_uint32_to_uint64(v_hi32_7410_);
v___x_7413_ = lean_uint64_shift_left(v___x_7412_, v___x_7404_);
v___x_7414_ = lean_uint64_lor(v___x_7411_, v___x_7413_);
return v___x_7414_;
}
v___jp_7415_:
{
if (v___y_7416_ == 0)
{
uint32_t v___x_7418_;
v___x_7418_ = 0;
v___y_7406_ = v___y_7417_;
v___y_7407_ = v___x_7418_;
goto v___jp_7405_;
}
else
{
uint32_t v___x_7419_;
v___x_7419_ = 512;
v___y_7406_ = v___y_7417_;
v___y_7407_ = v___x_7419_;
goto v___jp_7405_;
}
}
v___jp_7420_:
{
uint64_t v___x_7424_; uint64_t v___x_7425_; uint8_t v___x_7426_;
v___x_7424_ = 9223372036854775808ULL;
v___x_7425_ = lean_uint64_add(v___y_7423_, v___x_7424_);
v___x_7426_ = lean_uint64_dec_lt(v___x_7424_, v___x_7425_);
if (v___x_7426_ == 0)
{
v___y_7416_ = v___y_7422_;
v___y_7417_ = v___y_7421_;
goto v___jp_7415_;
}
else
{
v___y_7416_ = v___y_7422_;
v___y_7417_ = v___y_7423_;
goto v___jp_7415_;
}
}
v___jp_7427_:
{
uint64_t v___x_7431_; uint64_t v___x_7432_; uint64_t v___x_7433_; uint8_t v___x_7434_;
v___x_7431_ = 9223372036854775808ULL;
v___x_7432_ = lean_uint64_add(v_arg_7403_, v___x_7431_);
v___x_7433_ = lean_uint64_add(v___y_7430_, v___x_7431_);
v___x_7434_ = lean_uint64_dec_le(v___x_7432_, v___x_7433_);
if (v___x_7434_ == 0)
{
v___y_7421_ = v___y_7428_;
v___y_7422_ = v___y_7429_;
v___y_7423_ = v___y_7430_;
goto v___jp_7420_;
}
else
{
v___y_7421_ = v___y_7428_;
v___y_7422_ = v___y_7429_;
v___y_7423_ = v_arg_7403_;
goto v___jp_7420_;
}
}
v___jp_7435_:
{
uint64_t v___x_7439_; uint64_t v___x_7440_; uint8_t v___x_7441_;
v___x_7439_ = 9223372036854775808ULL;
v___x_7440_ = lean_uint64_add(v___y_7438_, v___x_7439_);
v___x_7441_ = lean_uint64_dec_lt(v___x_7439_, v___x_7440_);
if (v___x_7441_ == 0)
{
v___y_7428_ = v___y_7436_;
v___y_7429_ = v___y_7437_;
v___y_7430_ = v___y_7436_;
goto v___jp_7427_;
}
else
{
v___y_7428_ = v___y_7436_;
v___y_7429_ = v___y_7437_;
v___y_7430_ = v___y_7438_;
goto v___jp_7427_;
}
}
v___jp_7442_:
{
if (v___y_7445_ == 0)
{
v___y_7436_ = v___y_7444_;
v___y_7437_ = v___y_7447_;
v___y_7438_ = v___y_7448_;
goto v___jp_7435_;
}
else
{
if (v___y_7443_ == 0)
{
v___y_7436_ = v___y_7444_;
v___y_7437_ = v___y_7447_;
v___y_7438_ = v___y_7446_;
goto v___jp_7435_;
}
else
{
v___y_7436_ = v___y_7444_;
v___y_7437_ = v___y_7447_;
v___y_7438_ = v___y_7448_;
goto v___jp_7435_;
}
}
}
v___jp_7449_:
{
uint64_t v___x_7452_; uint64_t v_diff_7453_; uint64_t v___x_7454_; uint8_t v_aNeg_7455_; uint8_t v_bNeg_7456_; uint8_t v_dNeg_7457_;
v___x_7452_ = 0ULL;
v_diff_7453_ = lean_uint64_sub(v_height_7401_, v_client_7402_);
v___x_7454_ = 9223372036854775808ULL;
v_aNeg_7455_ = lean_uint64_dec_le(v___x_7454_, v_height_7401_);
v_bNeg_7456_ = lean_uint64_dec_le(v___x_7454_, v_client_7402_);
v_dNeg_7457_ = lean_uint64_dec_le(v___x_7454_, v_diff_7453_);
if (v_aNeg_7455_ == 0)
{
if (v_bNeg_7456_ == 0)
{
v___y_7436_ = v___x_7452_;
v___y_7437_ = v___y_7451_;
v___y_7438_ = v_diff_7453_;
goto v___jp_7435_;
}
else
{
if (v_dNeg_7457_ == 0)
{
v___y_7436_ = v___x_7452_;
v___y_7437_ = v___y_7451_;
v___y_7438_ = v_diff_7453_;
goto v___jp_7435_;
}
else
{
uint64_t v___x_7458_;
v___x_7458_ = 9223372036854775807ULL;
v___y_7436_ = v___x_7452_;
v___y_7437_ = v___y_7451_;
v___y_7438_ = v___x_7458_;
goto v___jp_7435_;
}
}
}
else
{
if (v_bNeg_7456_ == 0)
{
v___y_7443_ = v___y_7450_;
v___y_7444_ = v___x_7452_;
v___y_7445_ = v_dNeg_7457_;
v___y_7446_ = v_diff_7453_;
v___y_7447_ = v___y_7451_;
v___y_7448_ = v___x_7454_;
goto v___jp_7442_;
}
else
{
if (v___y_7450_ == 0)
{
v___y_7436_ = v___x_7452_;
v___y_7437_ = v___y_7451_;
v___y_7438_ = v_diff_7453_;
goto v___jp_7435_;
}
else
{
v___y_7443_ = v___y_7450_;
v___y_7444_ = v___x_7452_;
v___y_7445_ = v_dNeg_7457_;
v___y_7446_ = v_diff_7453_;
v___y_7447_ = v___y_7451_;
v___y_7448_ = v___x_7454_;
goto v___jp_7442_;
}
}
}
}
v___jp_7459_:
{
uint64_t v___x_7463_; uint64_t v___x_7464_; uint8_t v___x_7465_;
v___x_7463_ = 9223372036854775808ULL;
v___x_7464_ = lean_uint64_add(v___y_7462_, v___x_7463_);
v___x_7465_ = lean_uint64_dec_lt(v___x_7463_, v___x_7464_);
if (v___x_7465_ == 0)
{
v___y_7416_ = v___y_7460_;
v___y_7417_ = v___y_7461_;
goto v___jp_7415_;
}
else
{
v___y_7416_ = v___y_7460_;
v___y_7417_ = v___y_7462_;
goto v___jp_7415_;
}
}
v___jp_7466_:
{
uint64_t v___x_7470_; uint64_t v___x_7471_; uint8_t v___x_7472_;
v___x_7470_ = 9223372036854775808ULL;
v___x_7471_ = lean_uint64_add(v___y_7469_, v___x_7470_);
v___x_7472_ = lean_uint64_dec_lt(v___x_7470_, v___x_7471_);
if (v___x_7472_ == 0)
{
v___y_7416_ = v___y_7467_;
v___y_7417_ = v___y_7468_;
goto v___jp_7415_;
}
else
{
v___y_7416_ = v___y_7467_;
v___y_7417_ = v___y_7469_;
goto v___jp_7415_;
}
}
v___jp_7473_:
{
uint64_t v___x_7478_; uint64_t v___x_7479_; uint64_t v___x_7480_; uint8_t v___x_7481_;
v___x_7478_ = 9223372036854775808ULL;
v___x_7479_ = lean_uint64_add(v___y_7474_, v___x_7478_);
v___x_7480_ = lean_uint64_add(v___y_7477_, v___x_7478_);
v___x_7481_ = lean_uint64_dec_le(v___x_7479_, v___x_7480_);
if (v___x_7481_ == 0)
{
v___y_7467_ = v___y_7476_;
v___y_7468_ = v___y_7475_;
v___y_7469_ = v___y_7477_;
goto v___jp_7466_;
}
else
{
v___y_7467_ = v___y_7476_;
v___y_7468_ = v___y_7475_;
v___y_7469_ = v___y_7474_;
goto v___jp_7466_;
}
}
v___jp_7482_:
{
uint64_t v___x_7487_; uint64_t v___x_7488_; uint8_t v___x_7489_;
v___x_7487_ = 9223372036854775808ULL;
v___x_7488_ = lean_uint64_add(v___y_7486_, v___x_7487_);
v___x_7489_ = lean_uint64_dec_lt(v___x_7487_, v___x_7488_);
if (v___x_7489_ == 0)
{
v___y_7474_ = v___y_7483_;
v___y_7475_ = v___y_7485_;
v___y_7476_ = v___y_7484_;
v___y_7477_ = v___y_7485_;
goto v___jp_7473_;
}
else
{
v___y_7474_ = v___y_7483_;
v___y_7475_ = v___y_7485_;
v___y_7476_ = v___y_7484_;
v___y_7477_ = v___y_7486_;
goto v___jp_7473_;
}
}
v___jp_7490_:
{
if (v___y_7492_ == 0)
{
v___y_7483_ = v___y_7491_;
v___y_7484_ = v___y_7497_;
v___y_7485_ = v___y_7496_;
v___y_7486_ = v___y_7495_;
goto v___jp_7482_;
}
else
{
if (v___y_7494_ == 0)
{
v___y_7483_ = v___y_7491_;
v___y_7484_ = v___y_7497_;
v___y_7485_ = v___y_7496_;
v___y_7486_ = v___y_7493_;
goto v___jp_7482_;
}
else
{
v___y_7483_ = v___y_7491_;
v___y_7484_ = v___y_7497_;
v___y_7485_ = v___y_7496_;
v___y_7486_ = v___y_7495_;
goto v___jp_7482_;
}
}
}
v___jp_7498_:
{
uint64_t v___x_7502_; uint64_t v_diff_7503_; uint64_t v___x_7504_; uint8_t v_aNeg_7505_; uint8_t v_bNeg_7506_; uint8_t v_dNeg_7507_;
v___x_7502_ = 0ULL;
v_diff_7503_ = lean_uint64_sub(v_height_7401_, v_client_7402_);
v___x_7504_ = 9223372036854775808ULL;
v_aNeg_7505_ = lean_uint64_dec_le(v___x_7504_, v_height_7401_);
v_bNeg_7506_ = lean_uint64_dec_le(v___x_7504_, v_client_7402_);
v_dNeg_7507_ = lean_uint64_dec_le(v___x_7504_, v_diff_7503_);
if (v_aNeg_7505_ == 0)
{
if (v_bNeg_7506_ == 0)
{
v___y_7483_ = v___y_7501_;
v___y_7484_ = v___y_7500_;
v___y_7485_ = v___x_7502_;
v___y_7486_ = v_diff_7503_;
goto v___jp_7482_;
}
else
{
if (v_dNeg_7507_ == 0)
{
v___y_7483_ = v___y_7501_;
v___y_7484_ = v___y_7500_;
v___y_7485_ = v___x_7502_;
v___y_7486_ = v_diff_7503_;
goto v___jp_7482_;
}
else
{
uint64_t v___x_7508_;
v___x_7508_ = 9223372036854775807ULL;
v___y_7483_ = v___y_7501_;
v___y_7484_ = v___y_7500_;
v___y_7485_ = v___x_7502_;
v___y_7486_ = v___x_7508_;
goto v___jp_7482_;
}
}
}
else
{
if (v_bNeg_7506_ == 0)
{
v___y_7491_ = v___y_7501_;
v___y_7492_ = v_dNeg_7507_;
v___y_7493_ = v_diff_7503_;
v___y_7494_ = v___y_7499_;
v___y_7495_ = v___x_7504_;
v___y_7496_ = v___x_7502_;
v___y_7497_ = v___y_7500_;
goto v___jp_7490_;
}
else
{
if (v___y_7499_ == 0)
{
v___y_7483_ = v___y_7501_;
v___y_7484_ = v___y_7500_;
v___y_7485_ = v___x_7502_;
v___y_7486_ = v_diff_7503_;
goto v___jp_7482_;
}
else
{
v___y_7491_ = v___y_7501_;
v___y_7492_ = v_dNeg_7507_;
v___y_7493_ = v_diff_7503_;
v___y_7494_ = v___y_7499_;
v___y_7495_ = v___x_7504_;
v___y_7496_ = v___x_7502_;
v___y_7497_ = v___y_7500_;
goto v___jp_7490_;
}
}
}
}
v___jp_7509_:
{
uint64_t v___x_7513_; uint64_t v___x_7514_; uint8_t v___x_7515_;
v___x_7513_ = 9223372036854775808ULL;
v___x_7514_ = lean_uint64_add(v___y_7512_, v___x_7513_);
v___x_7515_ = lean_uint64_dec_lt(v___x_7513_, v___x_7514_);
if (v___x_7515_ == 0)
{
v___y_7416_ = v___y_7511_;
v___y_7417_ = v___y_7510_;
goto v___jp_7415_;
}
else
{
v___y_7416_ = v___y_7511_;
v___y_7417_ = v___y_7512_;
goto v___jp_7415_;
}
}
v___jp_7516_:
{
if (v___y_7521_ == 0)
{
v___y_7510_ = v___y_7518_;
v___y_7511_ = v___y_7522_;
v___y_7512_ = v___y_7519_;
goto v___jp_7509_;
}
else
{
v___y_7510_ = v___y_7518_;
v___y_7511_ = v___y_7522_;
v___y_7512_ = v___y_7520_;
goto v___jp_7509_;
}
}
v___jp_7523_:
{
uint8_t v___x_7527_;
v___x_7527_ = lean_uint8_dec_eq(v_opKind_7396_, v___y_7524_);
if (v___x_7527_ == 0)
{
uint8_t v___x_7528_; uint8_t v___x_7529_;
v___x_7528_ = 1;
v___x_7529_ = lean_uint8_dec_eq(v_opKind_7396_, v___x_7528_);
if (v___x_7529_ == 0)
{
uint8_t v___x_7530_; uint8_t v___x_7531_;
v___x_7530_ = 2;
v___x_7531_ = lean_uint8_dec_eq(v_opKind_7396_, v___x_7530_);
if (v___x_7531_ == 0)
{
uint64_t v___x_7532_; uint64_t v_diff_7533_; uint64_t v___x_7534_; uint8_t v_aNeg_7535_; uint8_t v_bNeg_7536_; uint8_t v_dNeg_7537_;
v___x_7532_ = 0ULL;
v_diff_7533_ = lean_uint64_sub(v_height_7401_, v_client_7402_);
v___x_7534_ = 9223372036854775808ULL;
v_aNeg_7535_ = lean_uint64_dec_le(v___x_7534_, v_height_7401_);
v_bNeg_7536_ = lean_uint64_dec_le(v___x_7534_, v_client_7402_);
v_dNeg_7537_ = lean_uint64_dec_le(v___x_7534_, v_diff_7533_);
if (v_aNeg_7535_ == 0)
{
if (v_bNeg_7536_ == 0)
{
v___y_7460_ = v___y_7526_;
v___y_7461_ = v___x_7532_;
v___y_7462_ = v_diff_7533_;
goto v___jp_7459_;
}
else
{
if (v_dNeg_7537_ == 0)
{
v___y_7460_ = v___y_7526_;
v___y_7461_ = v___x_7532_;
v___y_7462_ = v_diff_7533_;
goto v___jp_7459_;
}
else
{
uint64_t v___x_7538_;
v___x_7538_ = 9223372036854775807ULL;
v___y_7460_ = v___y_7526_;
v___y_7461_ = v___x_7532_;
v___y_7462_ = v___x_7538_;
goto v___jp_7459_;
}
}
}
else
{
if (v_bNeg_7536_ == 0)
{
if (v_dNeg_7537_ == 0)
{
v___y_7460_ = v___y_7526_;
v___y_7461_ = v___x_7532_;
v___y_7462_ = v___x_7534_;
goto v___jp_7459_;
}
else
{
v___y_7460_ = v___y_7526_;
v___y_7461_ = v___x_7532_;
v___y_7462_ = v_diff_7533_;
goto v___jp_7459_;
}
}
else
{
v___y_7460_ = v___y_7526_;
v___y_7461_ = v___x_7532_;
v___y_7462_ = v_diff_7533_;
goto v___jp_7459_;
}
}
}
else
{
v___y_7450_ = v___x_7527_;
v___y_7451_ = v___y_7526_;
goto v___jp_7449_;
}
}
else
{
v___y_7450_ = v___x_7527_;
v___y_7451_ = v___y_7526_;
goto v___jp_7449_;
}
}
else
{
uint8_t v___x_7539_; uint8_t v___x_7540_;
v___x_7539_ = 1;
v___x_7540_ = lean_uint8_dec_eq(v_pinned_7397_, v___x_7539_);
if (v___x_7540_ == 0)
{
uint64_t v_sum_7541_; uint64_t v___x_7542_; uint8_t v_aNeg_7543_; uint8_t v_bNeg_7544_; uint8_t v_sNeg_7545_;
v_sum_7541_ = lean_uint64_add(v_curTop_7400_, v_arg_7403_);
v___x_7542_ = 9223372036854775808ULL;
v_aNeg_7543_ = lean_uint64_dec_le(v___x_7542_, v_curTop_7400_);
v_bNeg_7544_ = lean_uint64_dec_le(v___x_7542_, v_arg_7403_);
v_sNeg_7545_ = lean_uint64_dec_le(v___x_7542_, v_sum_7541_);
if (v_aNeg_7543_ == 0)
{
if (v_bNeg_7544_ == 0)
{
if (v_sNeg_7545_ == 0)
{
v___y_7499_ = v___x_7540_;
v___y_7500_ = v___y_7526_;
v___y_7501_ = v_sum_7541_;
goto v___jp_7498_;
}
else
{
uint64_t v___x_7546_;
v___x_7546_ = 9223372036854775807ULL;
v___y_7499_ = v___x_7540_;
v___y_7500_ = v___y_7526_;
v___y_7501_ = v___x_7546_;
goto v___jp_7498_;
}
}
else
{
v___y_7499_ = v___x_7540_;
v___y_7500_ = v___y_7526_;
v___y_7501_ = v_sum_7541_;
goto v___jp_7498_;
}
}
else
{
if (v_bNeg_7544_ == 0)
{
v___y_7499_ = v___x_7540_;
v___y_7500_ = v___y_7526_;
v___y_7501_ = v_sum_7541_;
goto v___jp_7498_;
}
else
{
if (v_sNeg_7545_ == 0)
{
v___y_7499_ = v___x_7540_;
v___y_7500_ = v___y_7526_;
v___y_7501_ = v___x_7542_;
goto v___jp_7498_;
}
else
{
v___y_7499_ = v___x_7540_;
v___y_7500_ = v___y_7526_;
v___y_7501_ = v_sum_7541_;
goto v___jp_7498_;
}
}
}
}
else
{
uint64_t v___x_7547_; uint64_t v_diff_7548_; uint64_t v___x_7549_; uint8_t v_aNeg_7550_; uint8_t v_bNeg_7551_; uint8_t v_dNeg_7552_;
v___x_7547_ = 0ULL;
v_diff_7548_ = lean_uint64_sub(v_height_7401_, v_client_7402_);
v___x_7549_ = 9223372036854775808ULL;
v_aNeg_7550_ = lean_uint64_dec_le(v___x_7549_, v_height_7401_);
v_bNeg_7551_ = lean_uint64_dec_le(v___x_7549_, v_client_7402_);
v_dNeg_7552_ = lean_uint64_dec_le(v___x_7549_, v_diff_7548_);
if (v_aNeg_7550_ == 0)
{
if (v_bNeg_7551_ == 0)
{
v___y_7510_ = v___x_7547_;
v___y_7511_ = v___y_7526_;
v___y_7512_ = v_diff_7548_;
goto v___jp_7509_;
}
else
{
if (v_dNeg_7552_ == 0)
{
v___y_7510_ = v___x_7547_;
v___y_7511_ = v___y_7526_;
v___y_7512_ = v_diff_7548_;
goto v___jp_7509_;
}
else
{
uint64_t v___x_7553_;
v___x_7553_ = 9223372036854775807ULL;
v___y_7510_ = v___x_7547_;
v___y_7511_ = v___y_7526_;
v___y_7512_ = v___x_7553_;
goto v___jp_7509_;
}
}
}
else
{
if (v_bNeg_7551_ == 0)
{
v___y_7517_ = v___y_7525_;
v___y_7518_ = v___x_7547_;
v___y_7519_ = v___x_7549_;
v___y_7520_ = v_diff_7548_;
v___y_7521_ = v_dNeg_7552_;
v___y_7522_ = v___y_7526_;
goto v___jp_7516_;
}
else
{
v___y_7510_ = v___x_7547_;
v___y_7511_ = v___y_7526_;
v___y_7512_ = v_diff_7548_;
goto v___jp_7509_;
}
}
}
}
}
v___jp_7554_:
{
uint64_t v___x_7560_; uint64_t v___x_7561_; uint64_t v___x_7562_; uint8_t v___x_7563_;
v___x_7560_ = 9223372036854775808ULL;
v___x_7561_ = 9223372036854775832ULL;
v___x_7562_ = lean_uint64_add(v___y_7559_, v___x_7560_);
v___x_7563_ = lean_uint64_dec_le(v___x_7561_, v___x_7562_);
if (v___x_7563_ == 0)
{
v___y_7524_ = v___y_7555_;
v___y_7525_ = v___y_7556_;
v___y_7526_ = v___y_7558_;
goto v___jp_7523_;
}
else
{
v___y_7524_ = v___y_7555_;
v___y_7525_ = v___y_7556_;
v___y_7526_ = v___y_7557_;
goto v___jp_7523_;
}
}
v___jp_7564_:
{
if (v___y_7572_ == 0)
{
v___y_7555_ = v___y_7565_;
v___y_7556_ = v___y_7567_;
v___y_7557_ = v___y_7568_;
v___y_7558_ = v___y_7570_;
v___y_7559_ = v___y_7571_;
goto v___jp_7554_;
}
else
{
if (v___y_7569_ == 0)
{
v___y_7555_ = v___y_7565_;
v___y_7556_ = v___y_7567_;
v___y_7557_ = v___y_7568_;
v___y_7558_ = v___y_7570_;
v___y_7559_ = v___y_7566_;
goto v___jp_7554_;
}
else
{
v___y_7555_ = v___y_7565_;
v___y_7556_ = v___y_7567_;
v___y_7557_ = v___y_7568_;
v___y_7558_ = v___y_7570_;
v___y_7559_ = v___y_7571_;
goto v___jp_7554_;
}
}
}
v___jp_7573_:
{
uint64_t v_diff_7579_; uint64_t v___x_7580_; uint8_t v_aNeg_7581_; uint8_t v_bNeg_7582_; uint8_t v_dNeg_7583_;
v_diff_7579_ = lean_uint64_sub(v___y_7578_, v_client_7402_);
v___x_7580_ = 9223372036854775808ULL;
v_aNeg_7581_ = lean_uint64_dec_le(v___x_7580_, v___y_7578_);
v_bNeg_7582_ = lean_uint64_dec_le(v___x_7580_, v_client_7402_);
v_dNeg_7583_ = lean_uint64_dec_le(v___x_7580_, v_diff_7579_);
if (v_aNeg_7581_ == 0)
{
if (v_bNeg_7582_ == 0)
{
v___y_7555_ = v___y_7574_;
v___y_7556_ = v___y_7575_;
v___y_7557_ = v___y_7576_;
v___y_7558_ = v___y_7577_;
v___y_7559_ = v_diff_7579_;
goto v___jp_7554_;
}
else
{
if (v_dNeg_7583_ == 0)
{
v___y_7555_ = v___y_7574_;
v___y_7556_ = v___y_7575_;
v___y_7557_ = v___y_7576_;
v___y_7558_ = v___y_7577_;
v___y_7559_ = v_diff_7579_;
goto v___jp_7554_;
}
else
{
uint64_t v___x_7584_;
v___x_7584_ = 9223372036854775807ULL;
v___y_7555_ = v___y_7574_;
v___y_7556_ = v___y_7575_;
v___y_7557_ = v___y_7576_;
v___y_7558_ = v___y_7577_;
v___y_7559_ = v___x_7584_;
goto v___jp_7554_;
}
}
}
else
{
if (v_bNeg_7582_ == 0)
{
v___y_7565_ = v___y_7574_;
v___y_7566_ = v_diff_7579_;
v___y_7567_ = v___y_7575_;
v___y_7568_ = v___y_7576_;
v___y_7569_ = v___y_7576_;
v___y_7570_ = v___y_7577_;
v___y_7571_ = v___x_7580_;
v___y_7572_ = v_dNeg_7583_;
goto v___jp_7564_;
}
else
{
if (v___y_7576_ == 0)
{
v___y_7555_ = v___y_7574_;
v___y_7556_ = v___y_7575_;
v___y_7557_ = v___y_7576_;
v___y_7558_ = v___y_7577_;
v___y_7559_ = v_diff_7579_;
goto v___jp_7554_;
}
else
{
v___y_7565_ = v___y_7574_;
v___y_7566_ = v_diff_7579_;
v___y_7567_ = v___y_7575_;
v___y_7568_ = v___y_7576_;
v___y_7569_ = v___y_7576_;
v___y_7570_ = v___y_7577_;
v___y_7571_ = v___x_7580_;
v___y_7572_ = v_dNeg_7583_;
goto v___jp_7564_;
}
}
}
}
v___jp_7585_:
{
if (v___y_7591_ == 0)
{
v___y_7574_ = v___y_7586_;
v___y_7575_ = v___y_7589_;
v___y_7576_ = v___y_7592_;
v___y_7577_ = v___y_7593_;
v___y_7578_ = v___y_7590_;
goto v___jp_7573_;
}
else
{
if (v___y_7588_ == 0)
{
v___y_7574_ = v___y_7586_;
v___y_7575_ = v___y_7589_;
v___y_7576_ = v___y_7592_;
v___y_7577_ = v___y_7593_;
v___y_7578_ = v___y_7587_;
goto v___jp_7573_;
}
else
{
v___y_7574_ = v___y_7586_;
v___y_7575_ = v___y_7589_;
v___y_7576_ = v___y_7592_;
v___y_7577_ = v___y_7593_;
v___y_7578_ = v___y_7590_;
goto v___jp_7573_;
}
}
}
v___jp_7594_:
{
if (v___y_7600_ == 0)
{
v___y_7524_ = v___y_7595_;
v___y_7525_ = v___y_7596_;
v___y_7526_ = v___y_7599_;
goto v___jp_7523_;
}
else
{
uint64_t v___x_7601_; uint64_t v___x_7602_; uint64_t v___x_7603_; uint8_t v___x_7604_;
v___x_7601_ = 9223372036854775808ULL;
v___x_7602_ = lean_uint64_add(v___y_7598_, v___x_7601_);
v___x_7603_ = lean_uint64_add(v_curTop_7400_, v___x_7601_);
v___x_7604_ = lean_uint64_dec_lt(v___x_7602_, v___x_7603_);
if (v___x_7604_ == 0)
{
v___y_7524_ = v___y_7595_;
v___y_7525_ = v___y_7596_;
v___y_7526_ = v___y_7599_;
goto v___jp_7523_;
}
else
{
uint64_t v_diff_7605_; uint8_t v_aNeg_7606_; uint8_t v_bNeg_7607_; uint8_t v_dNeg_7608_;
v_diff_7605_ = lean_uint64_sub(v_height_7401_, v___y_7598_);
v_aNeg_7606_ = lean_uint64_dec_le(v___x_7601_, v_height_7401_);
v_bNeg_7607_ = lean_uint64_dec_le(v___x_7601_, v___y_7598_);
v_dNeg_7608_ = lean_uint64_dec_le(v___x_7601_, v_diff_7605_);
if (v_aNeg_7606_ == 0)
{
if (v_bNeg_7607_ == 0)
{
v___y_7574_ = v___y_7595_;
v___y_7575_ = v___y_7596_;
v___y_7576_ = v___y_7597_;
v___y_7577_ = v___y_7599_;
v___y_7578_ = v_diff_7605_;
goto v___jp_7573_;
}
else
{
if (v_dNeg_7608_ == 0)
{
v___y_7574_ = v___y_7595_;
v___y_7575_ = v___y_7596_;
v___y_7576_ = v___y_7597_;
v___y_7577_ = v___y_7599_;
v___y_7578_ = v_diff_7605_;
goto v___jp_7573_;
}
else
{
uint64_t v___x_7609_;
v___x_7609_ = 9223372036854775807ULL;
v___y_7574_ = v___y_7595_;
v___y_7575_ = v___y_7596_;
v___y_7576_ = v___y_7597_;
v___y_7577_ = v___y_7599_;
v___y_7578_ = v___x_7609_;
goto v___jp_7573_;
}
}
}
else
{
if (v_bNeg_7607_ == 0)
{
v___y_7586_ = v___y_7595_;
v___y_7587_ = v_diff_7605_;
v___y_7588_ = v___y_7597_;
v___y_7589_ = v___y_7596_;
v___y_7590_ = v___x_7601_;
v___y_7591_ = v_dNeg_7608_;
v___y_7592_ = v___y_7597_;
v___y_7593_ = v___y_7599_;
goto v___jp_7585_;
}
else
{
if (v___y_7597_ == 0)
{
v___y_7574_ = v___y_7595_;
v___y_7575_ = v___y_7596_;
v___y_7576_ = v___y_7597_;
v___y_7577_ = v___y_7599_;
v___y_7578_ = v_diff_7605_;
goto v___jp_7573_;
}
else
{
v___y_7586_ = v___y_7595_;
v___y_7587_ = v_diff_7605_;
v___y_7588_ = v___y_7597_;
v___y_7589_ = v___y_7596_;
v___y_7590_ = v___x_7601_;
v___y_7591_ = v_dNeg_7608_;
v___y_7592_ = v___y_7597_;
v___y_7593_ = v___y_7599_;
goto v___jp_7585_;
}
}
}
}
}
}
v___jp_7610_:
{
if (v___y_7616_ == 0)
{
v___y_7595_ = v___y_7611_;
v___y_7596_ = v___y_7612_;
v___y_7597_ = v___y_7613_;
v___y_7598_ = v___y_7615_;
v___y_7599_ = v___y_7614_;
v___y_7600_ = v___y_7613_;
goto v___jp_7594_;
}
else
{
v___y_7595_ = v___y_7611_;
v___y_7596_ = v___y_7612_;
v___y_7597_ = v___y_7613_;
v___y_7598_ = v___y_7615_;
v___y_7599_ = v___y_7614_;
v___y_7600_ = v___y_7614_;
goto v___jp_7594_;
}
}
v___jp_7617_:
{
uint8_t v___x_7625_;
v___x_7625_ = lean_uint8_dec_eq(v_resized_7399_, v___y_7620_);
if (v___x_7625_ == 0)
{
v___y_7611_ = v___y_7618_;
v___y_7612_ = v___y_7619_;
v___y_7613_ = v___y_7621_;
v___y_7614_ = v___y_7623_;
v___y_7615_ = v___y_7624_;
v___y_7616_ = v___y_7622_;
goto v___jp_7610_;
}
else
{
v___y_7611_ = v___y_7618_;
v___y_7612_ = v___y_7619_;
v___y_7613_ = v___y_7621_;
v___y_7614_ = v___y_7623_;
v___y_7615_ = v___y_7624_;
v___y_7616_ = v___y_7621_;
goto v___jp_7610_;
}
}
v___jp_7626_:
{
uint64_t v___x_7635_; uint64_t v___x_7636_; uint8_t v___x_7637_;
v___x_7635_ = 9223372036854775808ULL;
v___x_7636_ = lean_uint64_add(v___y_7634_, v___x_7635_);
v___x_7637_ = lean_uint64_dec_lt(v___x_7635_, v___x_7636_);
if (v___x_7637_ == 0)
{
v___y_7618_ = v___y_7627_;
v___y_7619_ = v___y_7629_;
v___y_7620_ = v___y_7631_;
v___y_7621_ = v___y_7630_;
v___y_7622_ = v___y_7632_;
v___y_7623_ = v___y_7633_;
v___y_7624_ = v___y_7628_;
goto v___jp_7617_;
}
else
{
v___y_7618_ = v___y_7627_;
v___y_7619_ = v___y_7629_;
v___y_7620_ = v___y_7631_;
v___y_7621_ = v___y_7630_;
v___y_7622_ = v___y_7632_;
v___y_7623_ = v___y_7633_;
v___y_7624_ = v___y_7634_;
goto v___jp_7617_;
}
}
v___jp_7638_:
{
uint64_t v___x_7647_; uint64_t v___x_7648_; uint64_t v___x_7649_; uint8_t v___x_7650_;
v___x_7647_ = 9223372036854775808ULL;
v___x_7648_ = lean_uint64_add(v_arg_7403_, v___x_7647_);
v___x_7649_ = lean_uint64_add(v___y_7646_, v___x_7647_);
v___x_7650_ = lean_uint64_dec_le(v___x_7648_, v___x_7649_);
if (v___x_7650_ == 0)
{
v___y_7627_ = v___y_7639_;
v___y_7628_ = v___y_7640_;
v___y_7629_ = v___y_7641_;
v___y_7630_ = v___y_7643_;
v___y_7631_ = v___y_7642_;
v___y_7632_ = v___y_7644_;
v___y_7633_ = v___y_7645_;
v___y_7634_ = v___y_7646_;
goto v___jp_7626_;
}
else
{
v___y_7627_ = v___y_7639_;
v___y_7628_ = v___y_7640_;
v___y_7629_ = v___y_7641_;
v___y_7630_ = v___y_7643_;
v___y_7631_ = v___y_7642_;
v___y_7632_ = v___y_7644_;
v___y_7633_ = v___y_7645_;
v___y_7634_ = v_arg_7403_;
goto v___jp_7626_;
}
}
v___jp_7651_:
{
uint64_t v___x_7660_; uint64_t v___x_7661_; uint8_t v___x_7662_;
v___x_7660_ = 9223372036854775808ULL;
v___x_7661_ = lean_uint64_add(v___y_7659_, v___x_7660_);
v___x_7662_ = lean_uint64_dec_lt(v___x_7660_, v___x_7661_);
if (v___x_7662_ == 0)
{
v___y_7639_ = v___y_7652_;
v___y_7640_ = v___y_7653_;
v___y_7641_ = v___y_7654_;
v___y_7642_ = v___y_7656_;
v___y_7643_ = v___y_7655_;
v___y_7644_ = v___y_7657_;
v___y_7645_ = v___y_7658_;
v___y_7646_ = v___y_7653_;
goto v___jp_7638_;
}
else
{
v___y_7639_ = v___y_7652_;
v___y_7640_ = v___y_7653_;
v___y_7641_ = v___y_7654_;
v___y_7642_ = v___y_7656_;
v___y_7643_ = v___y_7655_;
v___y_7644_ = v___y_7657_;
v___y_7645_ = v___y_7658_;
v___y_7646_ = v___y_7659_;
goto v___jp_7638_;
}
}
v___jp_7663_:
{
if (v___y_7672_ == 0)
{
v___y_7652_ = v___y_7664_;
v___y_7653_ = v___y_7665_;
v___y_7654_ = v___y_7666_;
v___y_7655_ = v___y_7669_;
v___y_7656_ = v___y_7668_;
v___y_7657_ = v___y_7670_;
v___y_7658_ = v___y_7673_;
v___y_7659_ = v___y_7674_;
goto v___jp_7651_;
}
else
{
if (v___y_7667_ == 0)
{
v___y_7652_ = v___y_7664_;
v___y_7653_ = v___y_7665_;
v___y_7654_ = v___y_7666_;
v___y_7655_ = v___y_7669_;
v___y_7656_ = v___y_7668_;
v___y_7657_ = v___y_7670_;
v___y_7658_ = v___y_7673_;
v___y_7659_ = v___y_7671_;
goto v___jp_7651_;
}
else
{
v___y_7652_ = v___y_7664_;
v___y_7653_ = v___y_7665_;
v___y_7654_ = v___y_7666_;
v___y_7655_ = v___y_7669_;
v___y_7656_ = v___y_7668_;
v___y_7657_ = v___y_7670_;
v___y_7658_ = v___y_7673_;
v___y_7659_ = v___y_7674_;
goto v___jp_7651_;
}
}
}
v___jp_7675_:
{
uint8_t v___x_7682_; uint8_t v___x_7683_;
v___x_7682_ = 2;
v___x_7683_ = lean_uint8_dec_eq(v_opKind_7396_, v___x_7682_);
if (v___x_7683_ == 0)
{
v___y_7524_ = v___y_7676_;
v___y_7525_ = v___y_7677_;
v___y_7526_ = v___y_7679_;
goto v___jp_7523_;
}
else
{
uint64_t v___x_7684_; uint64_t v_diff_7685_; uint64_t v___x_7686_; uint8_t v_aNeg_7687_; uint8_t v_bNeg_7688_; uint8_t v_dNeg_7689_;
v___x_7684_ = 0ULL;
v_diff_7685_ = lean_uint64_sub(v_height_7401_, v_client_7402_);
v___x_7686_ = 9223372036854775808ULL;
v_aNeg_7687_ = lean_uint64_dec_le(v___x_7686_, v_height_7401_);
v_bNeg_7688_ = lean_uint64_dec_le(v___x_7686_, v_client_7402_);
v_dNeg_7689_ = lean_uint64_dec_le(v___x_7686_, v_diff_7685_);
if (v_aNeg_7687_ == 0)
{
if (v_bNeg_7688_ == 0)
{
v___y_7652_ = v___y_7676_;
v___y_7653_ = v___x_7684_;
v___y_7654_ = v___y_7677_;
v___y_7655_ = v___y_7681_;
v___y_7656_ = v___y_7678_;
v___y_7657_ = v___x_7683_;
v___y_7658_ = v___y_7680_;
v___y_7659_ = v_diff_7685_;
goto v___jp_7651_;
}
else
{
if (v_dNeg_7689_ == 0)
{
v___y_7652_ = v___y_7676_;
v___y_7653_ = v___x_7684_;
v___y_7654_ = v___y_7677_;
v___y_7655_ = v___y_7681_;
v___y_7656_ = v___y_7678_;
v___y_7657_ = v___x_7683_;
v___y_7658_ = v___y_7680_;
v___y_7659_ = v_diff_7685_;
goto v___jp_7651_;
}
else
{
uint64_t v___x_7690_;
v___x_7690_ = 9223372036854775807ULL;
v___y_7652_ = v___y_7676_;
v___y_7653_ = v___x_7684_;
v___y_7654_ = v___y_7677_;
v___y_7655_ = v___y_7681_;
v___y_7656_ = v___y_7678_;
v___y_7657_ = v___x_7683_;
v___y_7658_ = v___y_7680_;
v___y_7659_ = v___x_7690_;
goto v___jp_7651_;
}
}
}
else
{
if (v_bNeg_7688_ == 0)
{
v___y_7664_ = v___y_7676_;
v___y_7665_ = v___x_7684_;
v___y_7666_ = v___y_7677_;
v___y_7667_ = v___y_7681_;
v___y_7668_ = v___y_7678_;
v___y_7669_ = v___y_7681_;
v___y_7670_ = v___x_7683_;
v___y_7671_ = v_diff_7685_;
v___y_7672_ = v_dNeg_7689_;
v___y_7673_ = v___y_7680_;
v___y_7674_ = v___x_7686_;
goto v___jp_7663_;
}
else
{
if (v___y_7681_ == 0)
{
v___y_7652_ = v___y_7676_;
v___y_7653_ = v___x_7684_;
v___y_7654_ = v___y_7677_;
v___y_7655_ = v___y_7681_;
v___y_7656_ = v___y_7678_;
v___y_7657_ = v___x_7683_;
v___y_7658_ = v___y_7680_;
v___y_7659_ = v_diff_7685_;
goto v___jp_7651_;
}
else
{
v___y_7664_ = v___y_7676_;
v___y_7665_ = v___x_7684_;
v___y_7666_ = v___y_7677_;
v___y_7667_ = v___y_7681_;
v___y_7668_ = v___y_7678_;
v___y_7669_ = v___y_7681_;
v___y_7670_ = v___x_7683_;
v___y_7671_ = v_diff_7685_;
v___y_7672_ = v_dNeg_7689_;
v___y_7673_ = v___y_7680_;
v___y_7674_ = v___x_7686_;
goto v___jp_7663_;
}
}
}
}
}
v___jp_7691_:
{
uint64_t v___x_7697_; uint64_t v___x_7698_; uint64_t v___x_7699_; uint8_t v___x_7700_;
v___x_7697_ = 9223372036854775808ULL;
v___x_7698_ = lean_uint64_add(v___y_7696_, v___x_7697_);
v___x_7699_ = 9223372036854775832ULL;
v___x_7700_ = lean_uint64_dec_lt(v___x_7698_, v___x_7699_);
if (v___x_7700_ == 0)
{
v___y_7524_ = v___y_7692_;
v___y_7525_ = v___y_7693_;
v___y_7526_ = v___y_7695_;
goto v___jp_7523_;
}
else
{
v___y_7524_ = v___y_7692_;
v___y_7525_ = v___y_7693_;
v___y_7526_ = v___y_7694_;
goto v___jp_7523_;
}
}
v___jp_7701_:
{
if (v___y_7709_ == 0)
{
v___y_7692_ = v___y_7703_;
v___y_7693_ = v___y_7704_;
v___y_7694_ = v___y_7706_;
v___y_7695_ = v___y_7708_;
v___y_7696_ = v___y_7705_;
goto v___jp_7691_;
}
else
{
if (v___y_7707_ == 0)
{
v___y_7692_ = v___y_7703_;
v___y_7693_ = v___y_7704_;
v___y_7694_ = v___y_7706_;
v___y_7695_ = v___y_7708_;
v___y_7696_ = v___y_7702_;
goto v___jp_7691_;
}
else
{
v___y_7692_ = v___y_7703_;
v___y_7693_ = v___y_7704_;
v___y_7694_ = v___y_7706_;
v___y_7695_ = v___y_7708_;
v___y_7696_ = v___y_7705_;
goto v___jp_7691_;
}
}
}
v___jp_7710_:
{
uint64_t v_diff_7718_; uint8_t v_aNeg_7719_; uint8_t v_bNeg_7720_; uint8_t v_dNeg_7721_;
v_diff_7718_ = lean_uint64_sub(v___y_7717_, v_client_7402_);
v_aNeg_7719_ = lean_uint64_dec_le(v___y_7714_, v___y_7717_);
v_bNeg_7720_ = lean_uint64_dec_le(v___y_7714_, v_client_7402_);
v_dNeg_7721_ = lean_uint64_dec_le(v___y_7714_, v_diff_7718_);
if (v_aNeg_7719_ == 0)
{
if (v_bNeg_7720_ == 0)
{
v___y_7692_ = v___y_7711_;
v___y_7693_ = v___y_7712_;
v___y_7694_ = v___y_7715_;
v___y_7695_ = v___y_7716_;
v___y_7696_ = v_diff_7718_;
goto v___jp_7691_;
}
else
{
if (v_dNeg_7721_ == 0)
{
v___y_7692_ = v___y_7711_;
v___y_7693_ = v___y_7712_;
v___y_7694_ = v___y_7715_;
v___y_7695_ = v___y_7716_;
v___y_7696_ = v_diff_7718_;
goto v___jp_7691_;
}
else
{
uint64_t v___x_7722_;
v___x_7722_ = 9223372036854775807ULL;
v___y_7692_ = v___y_7711_;
v___y_7693_ = v___y_7712_;
v___y_7694_ = v___y_7715_;
v___y_7695_ = v___y_7716_;
v___y_7696_ = v___x_7722_;
goto v___jp_7691_;
}
}
}
else
{
if (v_bNeg_7720_ == 0)
{
v___y_7702_ = v_diff_7718_;
v___y_7703_ = v___y_7711_;
v___y_7704_ = v___y_7712_;
v___y_7705_ = v___y_7714_;
v___y_7706_ = v___y_7715_;
v___y_7707_ = v___y_7713_;
v___y_7708_ = v___y_7716_;
v___y_7709_ = v_dNeg_7721_;
goto v___jp_7701_;
}
else
{
if (v___y_7713_ == 0)
{
v___y_7692_ = v___y_7711_;
v___y_7693_ = v___y_7712_;
v___y_7694_ = v___y_7715_;
v___y_7695_ = v___y_7716_;
v___y_7696_ = v_diff_7718_;
goto v___jp_7691_;
}
else
{
v___y_7702_ = v_diff_7718_;
v___y_7703_ = v___y_7711_;
v___y_7704_ = v___y_7712_;
v___y_7705_ = v___y_7714_;
v___y_7706_ = v___y_7715_;
v___y_7707_ = v___y_7713_;
v___y_7708_ = v___y_7716_;
v___y_7709_ = v_dNeg_7721_;
goto v___jp_7701_;
}
}
}
}
v___jp_7723_:
{
uint64_t v___x_7730_; uint64_t v___x_7731_; uint64_t v___x_7732_; uint8_t v___x_7733_;
v___x_7730_ = 9223372036854775808ULL;
v___x_7731_ = lean_uint64_add(v___y_7729_, v___x_7730_);
v___x_7732_ = lean_uint64_add(v_curTop_7400_, v___x_7730_);
v___x_7733_ = lean_uint64_dec_lt(v___x_7731_, v___x_7732_);
if (v___x_7733_ == 0)
{
uint64_t v_diff_7734_; uint8_t v_aNeg_7735_; uint8_t v_bNeg_7736_; uint8_t v_dNeg_7737_;
v_diff_7734_ = lean_uint64_sub(v_height_7401_, v___y_7729_);
v_aNeg_7735_ = lean_uint64_dec_le(v___x_7730_, v_height_7401_);
v_bNeg_7736_ = lean_uint64_dec_le(v___x_7730_, v___y_7729_);
v_dNeg_7737_ = lean_uint64_dec_le(v___x_7730_, v_diff_7734_);
if (v_aNeg_7735_ == 0)
{
if (v_bNeg_7736_ == 0)
{
v___y_7711_ = v___y_7724_;
v___y_7712_ = v___y_7725_;
v___y_7713_ = v___x_7733_;
v___y_7714_ = v___x_7730_;
v___y_7715_ = v___y_7727_;
v___y_7716_ = v___y_7728_;
v___y_7717_ = v_diff_7734_;
goto v___jp_7710_;
}
else
{
if (v_dNeg_7737_ == 0)
{
v___y_7711_ = v___y_7724_;
v___y_7712_ = v___y_7725_;
v___y_7713_ = v___x_7733_;
v___y_7714_ = v___x_7730_;
v___y_7715_ = v___y_7727_;
v___y_7716_ = v___y_7728_;
v___y_7717_ = v_diff_7734_;
goto v___jp_7710_;
}
else
{
uint64_t v___x_7738_;
v___x_7738_ = 9223372036854775807ULL;
v___y_7711_ = v___y_7724_;
v___y_7712_ = v___y_7725_;
v___y_7713_ = v___x_7733_;
v___y_7714_ = v___x_7730_;
v___y_7715_ = v___y_7727_;
v___y_7716_ = v___y_7728_;
v___y_7717_ = v___x_7738_;
goto v___jp_7710_;
}
}
}
else
{
if (v_bNeg_7736_ == 0)
{
if (v_dNeg_7737_ == 0)
{
v___y_7711_ = v___y_7724_;
v___y_7712_ = v___y_7725_;
v___y_7713_ = v___x_7733_;
v___y_7714_ = v___x_7730_;
v___y_7715_ = v___y_7727_;
v___y_7716_ = v___y_7728_;
v___y_7717_ = v___x_7730_;
goto v___jp_7710_;
}
else
{
v___y_7711_ = v___y_7724_;
v___y_7712_ = v___y_7725_;
v___y_7713_ = v___x_7733_;
v___y_7714_ = v___x_7730_;
v___y_7715_ = v___y_7727_;
v___y_7716_ = v___y_7728_;
v___y_7717_ = v_diff_7734_;
goto v___jp_7710_;
}
}
else
{
v___y_7711_ = v___y_7724_;
v___y_7712_ = v___y_7725_;
v___y_7713_ = v___x_7733_;
v___y_7714_ = v___x_7730_;
v___y_7715_ = v___y_7727_;
v___y_7716_ = v___y_7728_;
v___y_7717_ = v_diff_7734_;
goto v___jp_7710_;
}
}
}
else
{
v___y_7524_ = v___y_7724_;
v___y_7525_ = v___y_7725_;
v___y_7526_ = v___y_7726_;
goto v___jp_7523_;
}
}
v___jp_7739_:
{
uint64_t v___x_7747_; uint64_t v___x_7748_; uint8_t v___x_7749_;
v___x_7747_ = 9223372036854775808ULL;
v___x_7748_ = lean_uint64_add(v___y_7746_, v___x_7747_);
v___x_7749_ = lean_uint64_dec_lt(v___x_7747_, v___x_7748_);
if (v___x_7749_ == 0)
{
v___y_7724_ = v___y_7740_;
v___y_7725_ = v___y_7742_;
v___y_7726_ = v___y_7744_;
v___y_7727_ = v___y_7743_;
v___y_7728_ = v___y_7745_;
v___y_7729_ = v___y_7741_;
goto v___jp_7723_;
}
else
{
v___y_7724_ = v___y_7740_;
v___y_7725_ = v___y_7742_;
v___y_7726_ = v___y_7744_;
v___y_7727_ = v___y_7743_;
v___y_7728_ = v___y_7745_;
v___y_7729_ = v___y_7746_;
goto v___jp_7723_;
}
}
v___jp_7750_:
{
uint64_t v___x_7758_; uint64_t v___x_7759_; uint64_t v___x_7760_; uint8_t v___x_7761_;
v___x_7758_ = 9223372036854775808ULL;
v___x_7759_ = lean_uint64_add(v_arg_7403_, v___x_7758_);
v___x_7760_ = lean_uint64_add(v___y_7757_, v___x_7758_);
v___x_7761_ = lean_uint64_dec_le(v___x_7759_, v___x_7760_);
if (v___x_7761_ == 0)
{
v___y_7740_ = v___y_7751_;
v___y_7741_ = v___y_7752_;
v___y_7742_ = v___y_7753_;
v___y_7743_ = v___y_7755_;
v___y_7744_ = v___y_7754_;
v___y_7745_ = v___y_7756_;
v___y_7746_ = v___y_7757_;
goto v___jp_7739_;
}
else
{
v___y_7740_ = v___y_7751_;
v___y_7741_ = v___y_7752_;
v___y_7742_ = v___y_7753_;
v___y_7743_ = v___y_7755_;
v___y_7744_ = v___y_7754_;
v___y_7745_ = v___y_7756_;
v___y_7746_ = v_arg_7403_;
goto v___jp_7739_;
}
}
v___jp_7762_:
{
uint64_t v___x_7770_; uint64_t v___x_7771_; uint8_t v___x_7772_;
v___x_7770_ = 9223372036854775808ULL;
v___x_7771_ = lean_uint64_add(v___y_7769_, v___x_7770_);
v___x_7772_ = lean_uint64_dec_lt(v___x_7770_, v___x_7771_);
if (v___x_7772_ == 0)
{
v___y_7751_ = v___y_7763_;
v___y_7752_ = v___y_7764_;
v___y_7753_ = v___y_7765_;
v___y_7754_ = v___y_7767_;
v___y_7755_ = v___y_7766_;
v___y_7756_ = v___y_7768_;
v___y_7757_ = v___y_7764_;
goto v___jp_7750_;
}
else
{
v___y_7751_ = v___y_7763_;
v___y_7752_ = v___y_7764_;
v___y_7753_ = v___y_7765_;
v___y_7754_ = v___y_7767_;
v___y_7755_ = v___y_7766_;
v___y_7756_ = v___y_7768_;
v___y_7757_ = v___y_7769_;
goto v___jp_7750_;
}
}
v___jp_7773_:
{
if (v___y_7783_ == 0)
{
v___y_7763_ = v___y_7775_;
v___y_7764_ = v___y_7776_;
v___y_7765_ = v___y_7778_;
v___y_7766_ = v___y_7781_;
v___y_7767_ = v___y_7780_;
v___y_7768_ = v___y_7782_;
v___y_7769_ = v___y_7777_;
goto v___jp_7762_;
}
else
{
if (v___y_7774_ == 0)
{
v___y_7763_ = v___y_7775_;
v___y_7764_ = v___y_7776_;
v___y_7765_ = v___y_7778_;
v___y_7766_ = v___y_7781_;
v___y_7767_ = v___y_7780_;
v___y_7768_ = v___y_7782_;
v___y_7769_ = v___y_7779_;
goto v___jp_7762_;
}
else
{
v___y_7763_ = v___y_7775_;
v___y_7764_ = v___y_7776_;
v___y_7765_ = v___y_7778_;
v___y_7766_ = v___y_7781_;
v___y_7767_ = v___y_7780_;
v___y_7768_ = v___y_7782_;
v___y_7769_ = v___y_7777_;
goto v___jp_7762_;
}
}
}
v___jp_7784_:
{
uint64_t v___x_7790_; uint64_t v_diff_7791_; uint64_t v___x_7792_; uint8_t v_aNeg_7793_; uint8_t v_bNeg_7794_; uint8_t v_dNeg_7795_;
v___x_7790_ = 0ULL;
v_diff_7791_ = lean_uint64_sub(v_height_7401_, v_client_7402_);
v___x_7792_ = 9223372036854775808ULL;
v_aNeg_7793_ = lean_uint64_dec_le(v___x_7792_, v_height_7401_);
v_bNeg_7794_ = lean_uint64_dec_le(v___x_7792_, v_client_7402_);
v_dNeg_7795_ = lean_uint64_dec_le(v___x_7792_, v_diff_7791_);
if (v_aNeg_7793_ == 0)
{
if (v_bNeg_7794_ == 0)
{
v___y_7763_ = v___y_7785_;
v___y_7764_ = v___x_7790_;
v___y_7765_ = v___y_7786_;
v___y_7766_ = v___y_7788_;
v___y_7767_ = v___y_7787_;
v___y_7768_ = v___y_7789_;
v___y_7769_ = v_diff_7791_;
goto v___jp_7762_;
}
else
{
if (v_dNeg_7795_ == 0)
{
v___y_7763_ = v___y_7785_;
v___y_7764_ = v___x_7790_;
v___y_7765_ = v___y_7786_;
v___y_7766_ = v___y_7788_;
v___y_7767_ = v___y_7787_;
v___y_7768_ = v___y_7789_;
v___y_7769_ = v_diff_7791_;
goto v___jp_7762_;
}
else
{
uint64_t v___x_7796_;
v___x_7796_ = 9223372036854775807ULL;
v___y_7763_ = v___y_7785_;
v___y_7764_ = v___x_7790_;
v___y_7765_ = v___y_7786_;
v___y_7766_ = v___y_7788_;
v___y_7767_ = v___y_7787_;
v___y_7768_ = v___y_7789_;
v___y_7769_ = v___x_7796_;
goto v___jp_7762_;
}
}
}
else
{
if (v_bNeg_7794_ == 0)
{
v___y_7774_ = v___y_7787_;
v___y_7775_ = v___y_7785_;
v___y_7776_ = v___x_7790_;
v___y_7777_ = v___x_7792_;
v___y_7778_ = v___y_7786_;
v___y_7779_ = v_diff_7791_;
v___y_7780_ = v___y_7787_;
v___y_7781_ = v___y_7788_;
v___y_7782_ = v___y_7789_;
v___y_7783_ = v_dNeg_7795_;
goto v___jp_7773_;
}
else
{
if (v___y_7787_ == 0)
{
v___y_7763_ = v___y_7785_;
v___y_7764_ = v___x_7790_;
v___y_7765_ = v___y_7786_;
v___y_7766_ = v___y_7788_;
v___y_7767_ = v___y_7787_;
v___y_7768_ = v___y_7789_;
v___y_7769_ = v_diff_7791_;
goto v___jp_7762_;
}
else
{
v___y_7774_ = v___y_7787_;
v___y_7775_ = v___y_7785_;
v___y_7776_ = v___x_7790_;
v___y_7777_ = v___x_7792_;
v___y_7778_ = v___y_7786_;
v___y_7779_ = v_diff_7791_;
v___y_7780_ = v___y_7787_;
v___y_7781_ = v___y_7788_;
v___y_7782_ = v___y_7789_;
v___y_7783_ = v_dNeg_7795_;
goto v___jp_7773_;
}
}
}
}
v___jp_7797_:
{
uint8_t v___x_7803_; uint8_t v___x_7804_;
v___x_7803_ = 3;
v___x_7804_ = lean_uint8_dec_le(v_opKind_7396_, v___x_7803_);
if (v___x_7804_ == 0)
{
uint32_t v___x_7805_; uint32_t v_lo32Err_7806_; uint64_t v___x_7807_; uint64_t v___x_7808_; uint64_t v___x_7809_; uint64_t v___x_7810_;
v___x_7805_ = 2;
v_lo32Err_7806_ = lean_uint32_lor(v___x_7805_, v___y_7799_);
v___x_7807_ = lean_uint32_to_uint64(v_lo32Err_7806_);
v___x_7808_ = lean_uint32_to_uint64(v___y_7801_);
v___x_7809_ = lean_uint64_shift_left(v___x_7808_, v___x_7404_);
v___x_7810_ = lean_uint64_lor(v___x_7807_, v___x_7809_);
return v___x_7810_;
}
else
{
if (v___y_7802_ == 0)
{
uint32_t v___x_7811_; uint32_t v_lo32Dom_7812_; uint64_t v___x_7813_; uint64_t v___x_7814_; uint64_t v___x_7815_; uint64_t v___x_7816_;
v___x_7811_ = 3;
v_lo32Dom_7812_ = lean_uint32_lor(v___x_7811_, v___y_7799_);
v___x_7813_ = lean_uint32_to_uint64(v_lo32Dom_7812_);
v___x_7814_ = lean_uint32_to_uint64(v___y_7801_);
v___x_7815_ = lean_uint64_shift_left(v___x_7814_, v___x_7404_);
v___x_7816_ = lean_uint64_lor(v___x_7813_, v___x_7815_);
return v___x_7816_;
}
else
{
uint8_t v___x_7817_; uint8_t v_pinBool_7818_; uint8_t v___x_7819_;
v___x_7817_ = 1;
v_pinBool_7818_ = lean_uint8_dec_eq(v_pinned_7397_, v___x_7817_);
v___x_7819_ = lean_uint8_dec_eq(v_opKind_7396_, v___y_7798_);
if (v___x_7819_ == 0)
{
uint8_t v___x_7820_;
v___x_7820_ = lean_uint8_dec_eq(v_opKind_7396_, v___x_7817_);
if (v___x_7820_ == 0)
{
uint8_t v___x_7821_; uint8_t v___x_7822_;
v___x_7821_ = 2;
v___x_7822_ = lean_uint8_dec_eq(v_opKind_7396_, v___x_7821_);
if (v___x_7822_ == 0)
{
v___y_7676_ = v___y_7798_;
v___y_7677_ = v___y_7800_;
v___y_7678_ = v___x_7817_;
v___y_7679_ = v___y_7802_;
v___y_7680_ = v_pinBool_7818_;
v___y_7681_ = v___x_7819_;
goto v___jp_7675_;
}
else
{
uint8_t v___x_7823_;
v___x_7823_ = lean_uint8_dec_eq(v_intent_7398_, v___x_7817_);
if (v___x_7823_ == 0)
{
v___y_7676_ = v___y_7798_;
v___y_7677_ = v___y_7800_;
v___y_7678_ = v___x_7817_;
v___y_7679_ = v___y_7802_;
v___y_7680_ = v_pinBool_7818_;
v___y_7681_ = v___x_7823_;
goto v___jp_7675_;
}
else
{
v___y_7785_ = v___y_7798_;
v___y_7786_ = v___y_7800_;
v___y_7787_ = v___x_7819_;
v___y_7788_ = v___y_7802_;
v___y_7789_ = v_pinBool_7818_;
goto v___jp_7784_;
}
}
}
else
{
v___y_7785_ = v___y_7798_;
v___y_7786_ = v___y_7800_;
v___y_7787_ = v___x_7819_;
v___y_7788_ = v___y_7802_;
v___y_7789_ = v_pinBool_7818_;
goto v___jp_7784_;
}
}
else
{
v___y_7524_ = v___y_7798_;
v___y_7525_ = v___y_7800_;
v___y_7526_ = v_pinBool_7818_;
goto v___jp_7523_;
}
}
}
}
v___jp_7824_:
{
uint64_t v___x_7829_; uint8_t v___x_7830_;
v___x_7829_ = 1073741823ULL;
v___x_7830_ = lean_uint64_dec_le(v_arg_7403_, v___x_7829_);
if (v___x_7830_ == 0)
{
uint64_t v___x_7831_; uint8_t v___x_7832_;
v___x_7831_ = 18446744072635809792ULL;
v___x_7832_ = lean_uint64_dec_le(v___x_7831_, v_arg_7403_);
v___y_7798_ = v___y_7825_;
v___y_7799_ = v___y_7826_;
v___y_7800_ = v___y_7827_;
v___y_7801_ = v___y_7828_;
v___y_7802_ = v___x_7832_;
goto v___jp_7797_;
}
else
{
v___y_7798_ = v___y_7825_;
v___y_7799_ = v___y_7826_;
v___y_7800_ = v___y_7827_;
v___y_7801_ = v___y_7828_;
v___y_7802_ = v___x_7830_;
goto v___jp_7797_;
}
}
v___jp_7833_:
{
uint64_t v___x_7838_; uint8_t v___x_7839_;
v___x_7838_ = 1073741823ULL;
v___x_7839_ = lean_uint64_dec_le(v_client_7402_, v___x_7838_);
if (v___x_7839_ == 0)
{
uint64_t v___x_7840_; uint8_t v___x_7841_;
v___x_7840_ = 18446744072635809792ULL;
v___x_7841_ = lean_uint64_dec_le(v___x_7840_, v_client_7402_);
if (v___x_7841_ == 0)
{
v___y_7798_ = v___y_7834_;
v___y_7799_ = v___y_7835_;
v___y_7800_ = v___y_7836_;
v___y_7801_ = v___y_7837_;
v___y_7802_ = v___x_7841_;
goto v___jp_7797_;
}
else
{
v___y_7825_ = v___y_7834_;
v___y_7826_ = v___y_7835_;
v___y_7827_ = v___y_7836_;
v___y_7828_ = v___y_7837_;
goto v___jp_7824_;
}
}
else
{
v___y_7825_ = v___y_7834_;
v___y_7826_ = v___y_7835_;
v___y_7827_ = v___y_7836_;
v___y_7828_ = v___y_7837_;
goto v___jp_7824_;
}
}
v___jp_7842_:
{
uint64_t v___x_7847_; uint8_t v___x_7848_;
v___x_7847_ = 1073741823ULL;
v___x_7848_ = lean_uint64_dec_le(v_height_7401_, v___x_7847_);
if (v___x_7848_ == 0)
{
uint64_t v___x_7849_; uint8_t v___x_7850_;
v___x_7849_ = 18446744072635809792ULL;
v___x_7850_ = lean_uint64_dec_le(v___x_7849_, v_height_7401_);
if (v___x_7850_ == 0)
{
v___y_7798_ = v___y_7843_;
v___y_7799_ = v___y_7844_;
v___y_7800_ = v___y_7845_;
v___y_7801_ = v___y_7846_;
v___y_7802_ = v___x_7850_;
goto v___jp_7797_;
}
else
{
v___y_7834_ = v___y_7843_;
v___y_7835_ = v___y_7844_;
v___y_7836_ = v___y_7845_;
v___y_7837_ = v___y_7846_;
goto v___jp_7833_;
}
}
else
{
v___y_7834_ = v___y_7843_;
v___y_7835_ = v___y_7844_;
v___y_7836_ = v___y_7845_;
v___y_7837_ = v___y_7846_;
goto v___jp_7833_;
}
}
v___jp_7851_:
{
uint64_t v___x_7856_; uint8_t v___x_7857_;
v___x_7856_ = 1073741823ULL;
v___x_7857_ = lean_uint64_dec_le(v_curTop_7400_, v___x_7856_);
if (v___x_7857_ == 0)
{
uint64_t v___x_7858_; uint8_t v___x_7859_;
v___x_7858_ = 18446744072635809792ULL;
v___x_7859_ = lean_uint64_dec_le(v___x_7858_, v_curTop_7400_);
if (v___x_7859_ == 0)
{
v___y_7798_ = v___y_7852_;
v___y_7799_ = v___y_7853_;
v___y_7800_ = v___y_7854_;
v___y_7801_ = v___y_7855_;
v___y_7802_ = v___x_7859_;
goto v___jp_7797_;
}
else
{
v___y_7843_ = v___y_7852_;
v___y_7844_ = v___y_7853_;
v___y_7845_ = v___y_7854_;
v___y_7846_ = v___y_7855_;
goto v___jp_7842_;
}
}
else
{
v___y_7843_ = v___y_7852_;
v___y_7844_ = v___y_7853_;
v___y_7845_ = v___y_7854_;
v___y_7846_ = v___y_7855_;
goto v___jp_7842_;
}
}
v___jp_7860_:
{
uint64_t v___x_7865_; uint8_t v___x_7866_;
v___x_7865_ = 4294967295ULL;
v___x_7866_ = lean_uint64_dec_le(v___y_7864_, v___x_7865_);
if (v___x_7866_ == 0)
{
uint32_t v___x_7867_;
v___x_7867_ = 4294967295;
v___y_7852_ = v___y_7861_;
v___y_7853_ = v___y_7862_;
v___y_7854_ = v___y_7863_;
v___y_7855_ = v___x_7867_;
goto v___jp_7851_;
}
else
{
uint32_t v___x_7868_;
v___x_7868_ = lean_uint64_to_uint32(v___y_7864_);
v___y_7852_ = v___y_7861_;
v___y_7853_ = v___y_7862_;
v___y_7854_ = v___y_7863_;
v___y_7855_ = v___x_7868_;
goto v___jp_7851_;
}
}
v___jp_7869_:
{
uint64_t v___x_7873_; uint64_t v___x_7874_; uint8_t v___x_7875_;
v___x_7873_ = 9223372036854775808ULL;
v___x_7874_ = lean_uint64_add(v_curTop_7400_, v___x_7873_);
v___x_7875_ = lean_uint64_dec_lt(v___x_7873_, v___x_7874_);
if (v___x_7875_ == 0)
{
uint64_t v___x_7876_;
v___x_7876_ = 0ULL;
v___y_7861_ = v___y_7870_;
v___y_7862_ = v___y_7872_;
v___y_7863_ = v___y_7871_;
v___y_7864_ = v___x_7876_;
goto v___jp_7860_;
}
else
{
v___y_7861_ = v___y_7870_;
v___y_7862_ = v___y_7872_;
v___y_7863_ = v___y_7871_;
v___y_7864_ = v_curTop_7400_;
goto v___jp_7860_;
}
}
v___jp_7877_:
{
uint8_t v___x_7881_; uint8_t v___x_7882_;
v___x_7881_ = 0;
v___x_7882_ = lean_uint8_dec_eq(v___y_7878_, v___x_7881_);
if (v___x_7882_ == 0)
{
uint32_t v___x_7883_; uint32_t v___x_7884_; uint64_t v___x_7885_; uint64_t v___x_7886_; uint64_t v___x_7887_; uint64_t v___x_7888_;
v___x_7883_ = lean_uint8_to_uint32(v___y_7878_);
v___x_7884_ = lean_uint32_lor(v___x_7883_, v___y_7879_);
v___x_7885_ = lean_uint32_to_uint64(v___x_7884_);
v___x_7886_ = lean_uint32_to_uint64(v___y_7880_);
v___x_7887_ = lean_uint64_shift_left(v___x_7886_, v___x_7404_);
v___x_7888_ = lean_uint64_lor(v___x_7885_, v___x_7887_);
return v___x_7888_;
}
else
{
uint8_t v___x_7889_; uint8_t v___x_7890_; uint8_t v___x_7891_;
v___x_7889_ = 0;
v___x_7890_ = 1;
v___x_7891_ = lean_uint8_dec_eq(v_pinned_7397_, v___x_7890_);
if (v___x_7891_ == 0)
{
uint32_t v___x_7892_;
v___x_7892_ = 0;
v___y_7870_ = v___x_7881_;
v___y_7871_ = v___x_7889_;
v___y_7872_ = v___x_7892_;
goto v___jp_7869_;
}
else
{
uint32_t v___x_7893_;
v___x_7893_ = 512;
v___y_7870_ = v___x_7881_;
v___y_7871_ = v___x_7889_;
v___y_7872_ = v___x_7893_;
goto v___jp_7869_;
}
}
}
v___jp_7894_:
{
uint64_t v___x_7898_; uint8_t v___x_7899_;
v___x_7898_ = 4294967295ULL;
v___x_7899_ = lean_uint64_dec_le(v___y_7897_, v___x_7898_);
if (v___x_7899_ == 0)
{
uint32_t v___x_7900_;
v___x_7900_ = 4294967295;
v___y_7878_ = v___y_7895_;
v___y_7879_ = v___y_7896_;
v___y_7880_ = v___x_7900_;
goto v___jp_7877_;
}
else
{
uint32_t v___x_7901_;
v___x_7901_ = lean_uint64_to_uint32(v___y_7897_);
v___y_7878_ = v___y_7895_;
v___y_7879_ = v___y_7896_;
v___y_7880_ = v___x_7901_;
goto v___jp_7877_;
}
}
v___jp_7902_:
{
uint64_t v___x_7905_; uint64_t v___x_7906_; uint8_t v___x_7907_;
v___x_7905_ = 9223372036854775808ULL;
v___x_7906_ = lean_uint64_add(v_curTop_7400_, v___x_7905_);
v___x_7907_ = lean_uint64_dec_lt(v___x_7905_, v___x_7906_);
if (v___x_7907_ == 0)
{
uint64_t v___x_7908_;
v___x_7908_ = 0ULL;
v___y_7895_ = v___y_7903_;
v___y_7896_ = v___y_7904_;
v___y_7897_ = v___x_7908_;
goto v___jp_7894_;
}
else
{
v___y_7895_ = v___y_7903_;
v___y_7896_ = v___y_7904_;
v___y_7897_ = v_curTop_7400_;
goto v___jp_7894_;
}
}
v___jp_7909_:
{
uint8_t v___x_7911_; uint8_t v___x_7912_;
v___x_7911_ = 1;
v___x_7912_ = lean_uint8_dec_eq(v_pinned_7397_, v___x_7911_);
if (v___x_7912_ == 0)
{
uint32_t v___x_7913_;
v___x_7913_ = 0;
v___y_7903_ = v___y_7910_;
v___y_7904_ = v___x_7913_;
goto v___jp_7902_;
}
else
{
uint32_t v___x_7914_;
v___x_7914_ = 512;
v___y_7903_ = v___y_7910_;
v___y_7904_ = v___x_7914_;
goto v___jp_7902_;
}
}
v___jp_7915_:
{
uint8_t v___x_7916_;
v___x_7916_ = lean_uint64_dec_le(v___x_7404_, v_outCap_7394_);
if (v___x_7916_ == 0)
{
uint8_t v___x_7917_;
v___x_7917_ = 5;
v___y_7910_ = v___x_7917_;
goto v___jp_7909_;
}
else
{
uint8_t v___x_7918_;
v___x_7918_ = 0;
v___y_7910_ = v___x_7918_;
goto v___jp_7909_;
}
}
v___jp_7919_:
{
uint8_t v___x_7920_;
v___x_7920_ = lean_uint64_dec_le(v_outCap_7394_, v_inPtr_7391_);
if (v___x_7920_ == 0)
{
uint8_t v___x_7921_;
v___x_7921_ = 9;
v___y_7910_ = v___x_7921_;
goto v___jp_7909_;
}
else
{
uint64_t v___x_7922_; uint8_t v___x_7923_;
v___x_7922_ = lean_uint64_sub(v_inPtr_7391_, v_outCap_7394_);
v___x_7923_ = lean_uint64_dec_le(v_outPtr_7393_, v___x_7922_);
if (v___x_7923_ == 0)
{
uint8_t v___x_7924_;
v___x_7924_ = 9;
v___y_7910_ = v___x_7924_;
goto v___jp_7909_;
}
else
{
goto v___jp_7915_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_wire_stream_slice_step(uint64_t v_inPtr_8009_, uint64_t v_inLen_8010_, uint64_t v_outPtr_8011_, uint64_t v_outCap_8012_, uint8_t v_is32Bit_8013_, uint32_t v_prevLen_8014_, uint32_t v_prevCommit_8015_, uint32_t v_prevCheckpoint_8016_, uint32_t v_newLen_8017_, uint32_t v_rawCommit_8018_, uint32_t v_maxOpenTailBytes_8019_){
_start:
{
uint64_t v___x_8020_; uint32_t v___y_8022_; uint32_t v___y_8023_; uint32_t v___y_8024_; uint32_t v___y_8040_; uint32_t v___y_8041_; uint32_t v___y_8042_; uint8_t v___y_8043_; uint32_t v___y_8047_; uint8_t v___y_8048_; uint8_t v___y_8049_; uint8_t v___y_8050_; uint8_t v___y_8051_; uint32_t v___y_8052_; uint32_t v___y_8053_; uint8_t v___y_8055_; uint8_t v___y_8056_; uint32_t v___y_8057_; uint8_t v___y_8058_; uint8_t v___y_8059_; uint32_t v___y_8060_; uint32_t v___y_8061_; uint8_t v___y_8065_; uint32_t v___y_8066_; uint8_t v___y_8067_; uint8_t v___y_8068_; uint8_t v___y_8069_; uint32_t v___y_8070_; uint32_t v___y_8071_; uint32_t v___y_8072_; uint8_t v___y_8075_; uint8_t v___y_8076_; uint32_t v___y_8077_; uint8_t v___y_8078_; uint8_t v___y_8079_; uint32_t v___y_8080_; uint32_t v___y_8081_; uint8_t v___y_8085_; uint8_t v___y_8086_; uint8_t v___y_8087_; uint8_t v___y_8088_; uint32_t v___y_8089_; uint32_t v___y_8090_; uint8_t v___y_8093_; uint8_t v___y_8094_; uint8_t v___y_8095_; uint8_t v___y_8096_; uint32_t v___y_8097_; uint32_t v___y_8098_; uint8_t v___y_8101_; uint8_t v___y_8102_; uint8_t v___y_8103_; uint32_t v___y_8104_; uint8_t v___y_8105_; uint8_t v___y_8108_; uint8_t v___x_8132_; uint8_t v___x_8133_;
v___x_8020_ = 32ULL;
v___x_8132_ = 1;
v___x_8133_ = lean_uint8_dec_le(v_is32Bit_8013_, v___x_8132_);
if (v___x_8133_ == 0)
{
uint8_t v___x_8134_;
v___x_8134_ = 6;
v___y_8108_ = v___x_8134_;
goto v___jp_8107_;
}
else
{
uint64_t v___x_8135_; uint8_t v___x_8136_; uint8_t v___y_8143_; uint8_t v___y_8146_; uint8_t v___y_8165_; uint8_t v___y_8182_;
v___x_8135_ = 0ULL;
v___x_8136_ = lean_uint64_dec_eq(v_inLen_8010_, v___x_8135_);
if (v___x_8136_ == 0)
{
uint8_t v___x_8186_;
v___x_8186_ = lean_uint64_dec_eq(v_inPtr_8009_, v___x_8135_);
if (v___x_8186_ == 0)
{
v___y_8182_ = v___x_8133_;
goto v___jp_8181_;
}
else
{
uint8_t v___x_8187_;
v___x_8187_ = 7;
v___y_8108_ = v___x_8187_;
goto v___jp_8107_;
}
}
else
{
v___y_8182_ = v___x_8133_;
goto v___jp_8181_;
}
v___jp_8137_:
{
if (v___x_8136_ == 0)
{
uint8_t v___x_8138_;
v___x_8138_ = lean_uint64_dec_eq(v_outCap_8012_, v___x_8135_);
if (v___x_8138_ == 0)
{
uint8_t v___x_8139_;
v___x_8139_ = lean_uint64_dec_le(v_inLen_8010_, v_outPtr_8011_);
if (v___x_8139_ == 0)
{
goto v___jp_8126_;
}
else
{
uint64_t v___x_8140_; uint8_t v___x_8141_;
v___x_8140_ = lean_uint64_sub(v_outPtr_8011_, v_inLen_8010_);
v___x_8141_ = lean_uint64_dec_le(v_inPtr_8009_, v___x_8140_);
if (v___x_8141_ == 0)
{
goto v___jp_8126_;
}
else
{
goto v___jp_8122_;
}
}
}
else
{
goto v___jp_8122_;
}
}
else
{
goto v___jp_8122_;
}
}
v___jp_8142_:
{
if (v___y_8143_ == 0)
{
uint8_t v___x_8144_;
v___x_8144_ = 8;
v___y_8108_ = v___x_8144_;
goto v___jp_8107_;
}
else
{
goto v___jp_8137_;
}
}
v___jp_8145_:
{
if (v___y_8146_ == 0)
{
uint8_t v___x_8147_;
v___x_8147_ = 8;
v___y_8108_ = v___x_8147_;
goto v___jp_8107_;
}
else
{
uint8_t v___x_8148_;
v___x_8148_ = lean_uint8_dec_eq(v_is32Bit_8013_, v___x_8132_);
if (v___x_8148_ == 0)
{
uint8_t v___x_8149_;
v___x_8149_ = lean_uint64_dec_eq(v_outPtr_8011_, v___x_8135_);
if (v___x_8149_ == 0)
{
uint8_t v___x_8150_;
v___x_8150_ = lean_uint64_dec_eq(v_outCap_8012_, v___x_8135_);
if (v___x_8150_ == 0)
{
uint64_t v___x_8151_; uint64_t v___x_8152_; uint64_t v___x_8153_; uint64_t v___x_8154_; uint8_t v___x_8155_;
v___x_8151_ = 1ULL;
v___x_8152_ = lean_uint64_sub(v_outPtr_8011_, v___x_8151_);
v___x_8153_ = 18446744073709551615ULL;
v___x_8154_ = lean_uint64_sub(v___x_8153_, v_outCap_8012_);
v___x_8155_ = lean_uint64_dec_le(v___x_8152_, v___x_8154_);
v___y_8143_ = v___x_8155_;
goto v___jp_8142_;
}
else
{
goto v___jp_8137_;
}
}
else
{
goto v___jp_8137_;
}
}
else
{
uint64_t v___x_8156_; uint8_t v___x_8157_;
v___x_8156_ = 4294967295ULL;
v___x_8157_ = lean_uint64_dec_le(v_outPtr_8011_, v___x_8156_);
if (v___x_8157_ == 0)
{
uint8_t v___x_8158_;
v___x_8158_ = 8;
v___y_8108_ = v___x_8158_;
goto v___jp_8107_;
}
else
{
uint8_t v___x_8159_;
v___x_8159_ = lean_uint64_dec_le(v_outCap_8012_, v___x_8156_);
if (v___x_8159_ == 0)
{
uint8_t v___x_8160_;
v___x_8160_ = 8;
v___y_8108_ = v___x_8160_;
goto v___jp_8107_;
}
else
{
uint64_t v___x_8161_; uint64_t v___x_8162_; uint8_t v___x_8163_;
v___x_8161_ = lean_uint64_add(v_outPtr_8011_, v_outCap_8012_);
v___x_8162_ = 4294967296ULL;
v___x_8163_ = lean_uint64_dec_le(v___x_8161_, v___x_8162_);
v___y_8143_ = v___x_8163_;
goto v___jp_8142_;
}
}
}
}
}
v___jp_8164_:
{
uint8_t v___x_8166_;
v___x_8166_ = lean_uint8_dec_eq(v_is32Bit_8013_, v___x_8132_);
if (v___x_8166_ == 0)
{
uint8_t v___x_8167_;
v___x_8167_ = lean_uint64_dec_eq(v_inPtr_8009_, v___x_8135_);
if (v___x_8167_ == 0)
{
if (v___x_8136_ == 0)
{
uint64_t v___x_8168_; uint64_t v___x_8169_; uint64_t v___x_8170_; uint64_t v___x_8171_; uint8_t v___x_8172_;
v___x_8168_ = 1ULL;
v___x_8169_ = lean_uint64_sub(v_inPtr_8009_, v___x_8168_);
v___x_8170_ = 18446744073709551615ULL;
v___x_8171_ = lean_uint64_sub(v___x_8170_, v_inLen_8010_);
v___x_8172_ = lean_uint64_dec_le(v___x_8169_, v___x_8171_);
v___y_8146_ = v___x_8172_;
goto v___jp_8145_;
}
else
{
v___y_8146_ = v___y_8165_;
goto v___jp_8145_;
}
}
else
{
v___y_8146_ = v___y_8165_;
goto v___jp_8145_;
}
}
else
{
uint64_t v___x_8173_; uint8_t v___x_8174_;
v___x_8173_ = 4294967295ULL;
v___x_8174_ = lean_uint64_dec_le(v_inPtr_8009_, v___x_8173_);
if (v___x_8174_ == 0)
{
uint8_t v___x_8175_;
v___x_8175_ = 8;
v___y_8108_ = v___x_8175_;
goto v___jp_8107_;
}
else
{
uint8_t v___x_8176_;
v___x_8176_ = lean_uint64_dec_le(v_inLen_8010_, v___x_8173_);
if (v___x_8176_ == 0)
{
uint8_t v___x_8177_;
v___x_8177_ = 8;
v___y_8108_ = v___x_8177_;
goto v___jp_8107_;
}
else
{
uint64_t v___x_8178_; uint64_t v___x_8179_; uint8_t v___x_8180_;
v___x_8178_ = lean_uint64_add(v_inPtr_8009_, v_inLen_8010_);
v___x_8179_ = 4294967296ULL;
v___x_8180_ = lean_uint64_dec_le(v___x_8178_, v___x_8179_);
v___y_8146_ = v___x_8180_;
goto v___jp_8145_;
}
}
}
}
v___jp_8181_:
{
uint8_t v___x_8183_;
v___x_8183_ = lean_uint64_dec_eq(v_outCap_8012_, v___x_8135_);
if (v___x_8183_ == 0)
{
uint8_t v___x_8184_;
v___x_8184_ = lean_uint64_dec_eq(v_outPtr_8011_, v___x_8135_);
if (v___x_8184_ == 0)
{
v___y_8165_ = v___y_8182_;
goto v___jp_8164_;
}
else
{
uint8_t v___x_8185_;
v___x_8185_ = 7;
v___y_8108_ = v___x_8185_;
goto v___jp_8107_;
}
}
else
{
v___y_8165_ = v___x_8133_;
goto v___jp_8164_;
}
}
}
v___jp_8021_:
{
uint64_t v___x_8025_; uint64_t v___x_8026_; uint64_t v___x_8027_; uint64_t v___x_8028_; uint64_t v___x_8029_; uint64_t v___x_8030_; uint32_t v_stepLo_8031_; uint32_t v___x_8032_; uint32_t v___x_8033_; uint8_t v___x_8034_;
v___x_8025_ = lean_uint32_to_uint64(v___y_8022_);
v___x_8026_ = lean_uint32_to_uint64(v___y_8024_);
v___x_8027_ = lean_uint64_shift_left(v___x_8026_, v___x_8020_);
v___x_8028_ = lean_uint64_lor(v___x_8025_, v___x_8027_);
v___x_8029_ = 4294967295ULL;
v___x_8030_ = lean_uint64_land(v___x_8028_, v___x_8029_);
v_stepLo_8031_ = lean_uint64_to_uint32(v___x_8030_);
v___x_8032_ = 256;
v___x_8033_ = lean_uint32_land(v_stepLo_8031_, v___x_8032_);
v___x_8034_ = lean_uint32_dec_eq(v___x_8033_, v___y_8023_);
if (v___x_8034_ == 0)
{
return v___x_8028_;
}
else
{
uint64_t v___x_8035_; uint64_t v___x_8036_; uint64_t v___x_8037_; uint64_t v___x_8038_;
v___x_8035_ = 3ULL;
v___x_8036_ = lean_uint32_to_uint64(v_prevCheckpoint_8016_);
v___x_8037_ = lean_uint64_shift_left(v___x_8036_, v___x_8020_);
v___x_8038_ = lean_uint64_lor(v___x_8035_, v___x_8037_);
return v___x_8038_;
}
}
v___jp_8039_:
{
if (v___y_8043_ == 0)
{
uint32_t v___x_8044_; uint32_t v___x_8045_;
v___x_8044_ = 257;
v___x_8045_ = lean_uint32_lor(v___x_8044_, v___y_8041_);
v___y_8022_ = v___x_8045_;
v___y_8023_ = v___y_8042_;
v___y_8024_ = v___y_8040_;
goto v___jp_8021_;
}
else
{
v___y_8022_ = v___y_8042_;
v___y_8023_ = v___y_8042_;
v___y_8024_ = v_prevCheckpoint_8016_;
goto v___jp_8021_;
}
}
v___jp_8046_:
{
if (v___y_8051_ == 0)
{
v___y_8040_ = v___y_8047_;
v___y_8041_ = v___y_8053_;
v___y_8042_ = v___y_8052_;
v___y_8043_ = v___y_8049_;
goto v___jp_8039_;
}
else
{
if (v___y_8048_ == 0)
{
v___y_8040_ = v___y_8047_;
v___y_8041_ = v___y_8053_;
v___y_8042_ = v___y_8052_;
v___y_8043_ = v___y_8049_;
goto v___jp_8039_;
}
else
{
v___y_8040_ = v___y_8047_;
v___y_8041_ = v___y_8053_;
v___y_8042_ = v___y_8052_;
v___y_8043_ = v___y_8050_;
goto v___jp_8039_;
}
}
}
v___jp_8054_:
{
uint8_t v___x_8062_;
v___x_8062_ = lean_uint32_dec_lt(v___y_8057_, v___y_8061_);
if (v___x_8062_ == 0)
{
v___y_8047_ = v___y_8061_;
v___y_8048_ = v___y_8055_;
v___y_8049_ = v___y_8056_;
v___y_8050_ = v___y_8059_;
v___y_8051_ = v___y_8058_;
v___y_8052_ = v___y_8060_;
v___y_8053_ = v___y_8060_;
goto v___jp_8046_;
}
else
{
uint32_t v___x_8063_;
v___x_8063_ = 512;
v___y_8047_ = v___y_8061_;
v___y_8048_ = v___y_8055_;
v___y_8049_ = v___y_8056_;
v___y_8050_ = v___y_8059_;
v___y_8051_ = v___y_8058_;
v___y_8052_ = v___y_8060_;
v___y_8053_ = v___x_8063_;
goto v___jp_8046_;
}
}
v___jp_8064_:
{
uint8_t v___x_8073_;
v___x_8073_ = lean_uint32_dec_le(v___y_8066_, v___y_8072_);
if (v___x_8073_ == 0)
{
v___y_8055_ = v___y_8065_;
v___y_8056_ = v___y_8067_;
v___y_8057_ = v___y_8070_;
v___y_8058_ = v___y_8069_;
v___y_8059_ = v___y_8068_;
v___y_8060_ = v___y_8071_;
v___y_8061_ = v___y_8066_;
goto v___jp_8054_;
}
else
{
v___y_8055_ = v___y_8065_;
v___y_8056_ = v___y_8067_;
v___y_8057_ = v___y_8070_;
v___y_8058_ = v___y_8069_;
v___y_8059_ = v___y_8068_;
v___y_8060_ = v___y_8071_;
v___y_8061_ = v___y_8072_;
goto v___jp_8054_;
}
}
v___jp_8074_:
{
uint8_t v___x_8082_;
v___x_8082_ = lean_uint32_dec_le(v_maxOpenTailBytes_8019_, v_newLen_8017_);
if (v___x_8082_ == 0)
{
v___y_8065_ = v___y_8075_;
v___y_8066_ = v___y_8081_;
v___y_8067_ = v___y_8076_;
v___y_8068_ = v___y_8079_;
v___y_8069_ = v___y_8078_;
v___y_8070_ = v___y_8077_;
v___y_8071_ = v___y_8080_;
v___y_8072_ = v___y_8080_;
goto v___jp_8064_;
}
else
{
uint32_t v___x_8083_;
v___x_8083_ = lean_uint32_sub(v_newLen_8017_, v_maxOpenTailBytes_8019_);
v___y_8065_ = v___y_8075_;
v___y_8066_ = v___y_8081_;
v___y_8067_ = v___y_8076_;
v___y_8068_ = v___y_8079_;
v___y_8069_ = v___y_8078_;
v___y_8070_ = v___y_8077_;
v___y_8071_ = v___y_8080_;
v___y_8072_ = v___x_8083_;
goto v___jp_8064_;
}
}
v___jp_8084_:
{
uint8_t v___x_8091_;
v___x_8091_ = lean_uint32_dec_le(v_prevCheckpoint_8016_, v___y_8090_);
if (v___x_8091_ == 0)
{
v___y_8075_ = v___y_8085_;
v___y_8076_ = v___y_8086_;
v___y_8077_ = v___y_8090_;
v___y_8078_ = v___y_8088_;
v___y_8079_ = v___y_8087_;
v___y_8080_ = v___y_8089_;
v___y_8081_ = v_prevCheckpoint_8016_;
goto v___jp_8074_;
}
else
{
v___y_8075_ = v___y_8085_;
v___y_8076_ = v___y_8086_;
v___y_8077_ = v___y_8090_;
v___y_8078_ = v___y_8088_;
v___y_8079_ = v___y_8087_;
v___y_8080_ = v___y_8089_;
v___y_8081_ = v___y_8090_;
goto v___jp_8074_;
}
}
v___jp_8092_:
{
uint8_t v___x_8099_;
v___x_8099_ = lean_uint32_dec_le(v_prevCommit_8015_, v___y_8098_);
if (v___x_8099_ == 0)
{
v___y_8085_ = v___y_8093_;
v___y_8086_ = v___y_8094_;
v___y_8087_ = v___y_8096_;
v___y_8088_ = v___y_8095_;
v___y_8089_ = v___y_8097_;
v___y_8090_ = v_prevCommit_8015_;
goto v___jp_8084_;
}
else
{
v___y_8085_ = v___y_8093_;
v___y_8086_ = v___y_8094_;
v___y_8087_ = v___y_8096_;
v___y_8088_ = v___y_8095_;
v___y_8089_ = v___y_8097_;
v___y_8090_ = v___y_8098_;
goto v___jp_8084_;
}
}
v___jp_8100_:
{
uint8_t v___x_8106_;
v___x_8106_ = lean_uint32_dec_le(v_rawCommit_8018_, v_newLen_8017_);
if (v___x_8106_ == 0)
{
v___y_8093_ = v___y_8105_;
v___y_8094_ = v___y_8101_;
v___y_8095_ = v___y_8102_;
v___y_8096_ = v___y_8103_;
v___y_8097_ = v___y_8104_;
v___y_8098_ = v_newLen_8017_;
goto v___jp_8092_;
}
else
{
v___y_8093_ = v___y_8105_;
v___y_8094_ = v___y_8101_;
v___y_8095_ = v___y_8102_;
v___y_8096_ = v___y_8103_;
v___y_8097_ = v___y_8104_;
v___y_8098_ = v_rawCommit_8018_;
goto v___jp_8092_;
}
}
v___jp_8107_:
{
uint8_t v___x_8109_; uint8_t v___x_8110_;
v___x_8109_ = 0;
v___x_8110_ = lean_uint8_dec_eq(v___y_8108_, v___x_8109_);
if (v___x_8110_ == 0)
{
uint32_t v___x_8111_; uint64_t v___x_8112_; uint64_t v___x_8113_; uint64_t v___x_8114_; uint64_t v___x_8115_;
v___x_8111_ = lean_uint8_to_uint32(v___y_8108_);
v___x_8112_ = lean_uint32_to_uint64(v___x_8111_);
v___x_8113_ = lean_uint32_to_uint64(v_prevCheckpoint_8016_);
v___x_8114_ = lean_uint64_shift_left(v___x_8113_, v___x_8020_);
v___x_8115_ = lean_uint64_lor(v___x_8112_, v___x_8114_);
return v___x_8115_;
}
else
{
uint8_t v___x_8116_; uint32_t v___x_8117_; uint8_t v_validCap_8118_; uint8_t v___x_8119_;
v___x_8116_ = 0;
v___x_8117_ = 0;
v_validCap_8118_ = lean_uint32_dec_lt(v___x_8117_, v_maxOpenTailBytes_8019_);
v___x_8119_ = lean_uint32_dec_le(v_prevCommit_8015_, v_prevCheckpoint_8016_);
if (v___x_8119_ == 0)
{
v___y_8101_ = v___x_8110_;
v___y_8102_ = v_validCap_8118_;
v___y_8103_ = v___x_8116_;
v___y_8104_ = v___x_8117_;
v___y_8105_ = v___x_8119_;
goto v___jp_8100_;
}
else
{
uint8_t v___x_8120_;
v___x_8120_ = lean_uint32_dec_le(v_prevCheckpoint_8016_, v_prevLen_8014_);
if (v___x_8120_ == 0)
{
v___y_8101_ = v___x_8110_;
v___y_8102_ = v_validCap_8118_;
v___y_8103_ = v___x_8116_;
v___y_8104_ = v___x_8117_;
v___y_8105_ = v___x_8120_;
goto v___jp_8100_;
}
else
{
uint8_t v___x_8121_;
v___x_8121_ = lean_uint32_dec_le(v_prevLen_8014_, v_newLen_8017_);
v___y_8101_ = v___x_8110_;
v___y_8102_ = v_validCap_8118_;
v___y_8103_ = v___x_8116_;
v___y_8104_ = v___x_8117_;
v___y_8105_ = v___x_8121_;
goto v___jp_8100_;
}
}
}
}
v___jp_8122_:
{
uint8_t v___x_8123_;
v___x_8123_ = lean_uint64_dec_le(v___x_8020_, v_outCap_8012_);
if (v___x_8123_ == 0)
{
uint8_t v___x_8124_;
v___x_8124_ = 5;
v___y_8108_ = v___x_8124_;
goto v___jp_8107_;
}
else
{
uint8_t v___x_8125_;
v___x_8125_ = 0;
v___y_8108_ = v___x_8125_;
goto v___jp_8107_;
}
}
v___jp_8126_:
{
uint8_t v___x_8127_;
v___x_8127_ = lean_uint64_dec_le(v_outCap_8012_, v_inPtr_8009_);
if (v___x_8127_ == 0)
{
uint8_t v___x_8128_;
v___x_8128_ = 9;
v___y_8108_ = v___x_8128_;
goto v___jp_8107_;
}
else
{
uint64_t v___x_8129_; uint8_t v___x_8130_;
v___x_8129_ = lean_uint64_sub(v_inPtr_8009_, v_outCap_8012_);
v___x_8130_ = lean_uint64_dec_le(v_outPtr_8011_, v___x_8129_);
if (v___x_8130_ == 0)
{
uint8_t v___x_8131_;
v___x_8131_ = 9;
v___y_8108_ = v___x_8131_;
goto v___jp_8107_;
}
else
{
goto v___jp_8122_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_wire_transcript_slice_step(uint64_t v_inPtr_8410_, uint64_t v_inLen_8411_, uint64_t v_outPtr_8412_, uint64_t v_outCap_8413_, uint8_t v_is32Bit_8414_, uint64_t v_lastAppliedSeq_8415_, uint64_t v_incomingSeq_8416_, uint32_t v_entryCount_8417_, uint8_t v_thinkingOpen_8418_, uint8_t v_normalizedAction_8419_, uint8_t v_isReplayFromLog_8420_){
_start:
{
uint64_t v___x_8421_; uint32_t v___y_8423_; uint32_t v___y_8424_; uint32_t v___y_8430_; uint8_t v___y_8437_; uint32_t v___y_8438_; uint8_t v___y_8440_; uint8_t v___y_8441_; uint8_t v___y_8442_; uint32_t v___y_8443_; uint8_t v___y_8444_; uint8_t v___y_8445_; uint8_t v___y_8446_; uint8_t v___y_8459_; uint8_t v___y_8460_; uint8_t v___y_8461_; uint32_t v___y_8462_; uint8_t v___y_8463_; uint8_t v___y_8464_; uint8_t v___y_8465_; uint8_t v___y_8473_; uint32_t v___y_8474_; uint8_t v___y_8475_; uint8_t v___y_8476_; uint8_t v___y_8477_; uint8_t v___y_8491_; uint8_t v___y_8492_; uint8_t v___y_8493_; uint32_t v___y_8494_; uint8_t v___y_8500_; uint32_t v___y_8501_; uint8_t v___y_8516_; uint8_t v___x_8531_; uint8_t v___x_8532_;
v___x_8421_ = 32ULL;
v___x_8531_ = 1;
v___x_8532_ = lean_uint8_dec_le(v_is32Bit_8414_, v___x_8531_);
if (v___x_8532_ == 0)
{
uint8_t v___x_8533_;
v___x_8533_ = 6;
v___y_8516_ = v___x_8533_;
goto v___jp_8515_;
}
else
{
uint64_t v___x_8534_; uint8_t v___x_8535_; uint8_t v___y_8542_; uint8_t v___y_8545_; uint8_t v___y_8564_; uint8_t v___y_8581_;
v___x_8534_ = 0ULL;
v___x_8535_ = lean_uint64_dec_eq(v_inLen_8411_, v___x_8534_);
if (v___x_8535_ == 0)
{
uint8_t v___x_8585_;
v___x_8585_ = lean_uint64_dec_eq(v_inPtr_8410_, v___x_8534_);
if (v___x_8585_ == 0)
{
v___y_8581_ = v___x_8532_;
goto v___jp_8580_;
}
else
{
uint8_t v___x_8586_;
v___x_8586_ = 7;
v___y_8516_ = v___x_8586_;
goto v___jp_8515_;
}
}
else
{
v___y_8581_ = v___x_8532_;
goto v___jp_8580_;
}
v___jp_8536_:
{
if (v___x_8535_ == 0)
{
uint8_t v___x_8537_;
v___x_8537_ = lean_uint64_dec_eq(v_outCap_8413_, v___x_8534_);
if (v___x_8537_ == 0)
{
uint8_t v___x_8538_;
v___x_8538_ = lean_uint64_dec_le(v_inLen_8411_, v_outPtr_8412_);
if (v___x_8538_ == 0)
{
goto v___jp_8525_;
}
else
{
uint64_t v___x_8539_; uint8_t v___x_8540_;
v___x_8539_ = lean_uint64_sub(v_outPtr_8412_, v_inLen_8411_);
v___x_8540_ = lean_uint64_dec_le(v_inPtr_8410_, v___x_8539_);
if (v___x_8540_ == 0)
{
goto v___jp_8525_;
}
else
{
goto v___jp_8521_;
}
}
}
else
{
goto v___jp_8521_;
}
}
else
{
goto v___jp_8521_;
}
}
v___jp_8541_:
{
if (v___y_8542_ == 0)
{
uint8_t v___x_8543_;
v___x_8543_ = 8;
v___y_8516_ = v___x_8543_;
goto v___jp_8515_;
}
else
{
goto v___jp_8536_;
}
}
v___jp_8544_:
{
if (v___y_8545_ == 0)
{
uint8_t v___x_8546_;
v___x_8546_ = 8;
v___y_8516_ = v___x_8546_;
goto v___jp_8515_;
}
else
{
uint8_t v___x_8547_;
v___x_8547_ = lean_uint8_dec_eq(v_is32Bit_8414_, v___x_8531_);
if (v___x_8547_ == 0)
{
uint8_t v___x_8548_;
v___x_8548_ = lean_uint64_dec_eq(v_outPtr_8412_, v___x_8534_);
if (v___x_8548_ == 0)
{
uint8_t v___x_8549_;
v___x_8549_ = lean_uint64_dec_eq(v_outCap_8413_, v___x_8534_);
if (v___x_8549_ == 0)
{
uint64_t v___x_8550_; uint64_t v___x_8551_; uint64_t v___x_8552_; uint64_t v___x_8553_; uint8_t v___x_8554_;
v___x_8550_ = 1ULL;
v___x_8551_ = lean_uint64_sub(v_outPtr_8412_, v___x_8550_);
v___x_8552_ = 18446744073709551615ULL;
v___x_8553_ = lean_uint64_sub(v___x_8552_, v_outCap_8413_);
v___x_8554_ = lean_uint64_dec_le(v___x_8551_, v___x_8553_);
v___y_8542_ = v___x_8554_;
goto v___jp_8541_;
}
else
{
goto v___jp_8536_;
}
}
else
{
goto v___jp_8536_;
}
}
else
{
uint64_t v___x_8555_; uint8_t v___x_8556_;
v___x_8555_ = 4294967295ULL;
v___x_8556_ = lean_uint64_dec_le(v_outPtr_8412_, v___x_8555_);
if (v___x_8556_ == 0)
{
uint8_t v___x_8557_;
v___x_8557_ = 8;
v___y_8516_ = v___x_8557_;
goto v___jp_8515_;
}
else
{
uint8_t v___x_8558_;
v___x_8558_ = lean_uint64_dec_le(v_outCap_8413_, v___x_8555_);
if (v___x_8558_ == 0)
{
uint8_t v___x_8559_;
v___x_8559_ = 8;
v___y_8516_ = v___x_8559_;
goto v___jp_8515_;
}
else
{
uint64_t v___x_8560_; uint64_t v___x_8561_; uint8_t v___x_8562_;
v___x_8560_ = lean_uint64_add(v_outPtr_8412_, v_outCap_8413_);
v___x_8561_ = 4294967296ULL;
v___x_8562_ = lean_uint64_dec_le(v___x_8560_, v___x_8561_);
v___y_8542_ = v___x_8562_;
goto v___jp_8541_;
}
}
}
}
}
v___jp_8563_:
{
uint8_t v___x_8565_;
v___x_8565_ = lean_uint8_dec_eq(v_is32Bit_8414_, v___x_8531_);
if (v___x_8565_ == 0)
{
uint8_t v___x_8566_;
v___x_8566_ = lean_uint64_dec_eq(v_inPtr_8410_, v___x_8534_);
if (v___x_8566_ == 0)
{
if (v___x_8535_ == 0)
{
uint64_t v___x_8567_; uint64_t v___x_8568_; uint64_t v___x_8569_; uint64_t v___x_8570_; uint8_t v___x_8571_;
v___x_8567_ = 1ULL;
v___x_8568_ = lean_uint64_sub(v_inPtr_8410_, v___x_8567_);
v___x_8569_ = 18446744073709551615ULL;
v___x_8570_ = lean_uint64_sub(v___x_8569_, v_inLen_8411_);
v___x_8571_ = lean_uint64_dec_le(v___x_8568_, v___x_8570_);
v___y_8545_ = v___x_8571_;
goto v___jp_8544_;
}
else
{
v___y_8545_ = v___y_8564_;
goto v___jp_8544_;
}
}
else
{
v___y_8545_ = v___y_8564_;
goto v___jp_8544_;
}
}
else
{
uint64_t v___x_8572_; uint8_t v___x_8573_;
v___x_8572_ = 4294967295ULL;
v___x_8573_ = lean_uint64_dec_le(v_inPtr_8410_, v___x_8572_);
if (v___x_8573_ == 0)
{
uint8_t v___x_8574_;
v___x_8574_ = 8;
v___y_8516_ = v___x_8574_;
goto v___jp_8515_;
}
else
{
uint8_t v___x_8575_;
v___x_8575_ = lean_uint64_dec_le(v_inLen_8411_, v___x_8572_);
if (v___x_8575_ == 0)
{
uint8_t v___x_8576_;
v___x_8576_ = 8;
v___y_8516_ = v___x_8576_;
goto v___jp_8515_;
}
else
{
uint64_t v___x_8577_; uint64_t v___x_8578_; uint8_t v___x_8579_;
v___x_8577_ = lean_uint64_add(v_inPtr_8410_, v_inLen_8411_);
v___x_8578_ = 4294967296ULL;
v___x_8579_ = lean_uint64_dec_le(v___x_8577_, v___x_8578_);
v___y_8545_ = v___x_8579_;
goto v___jp_8544_;
}
}
}
}
v___jp_8580_:
{
uint8_t v___x_8582_;
v___x_8582_ = lean_uint64_dec_eq(v_outCap_8413_, v___x_8534_);
if (v___x_8582_ == 0)
{
uint8_t v___x_8583_;
v___x_8583_ = lean_uint64_dec_eq(v_outPtr_8412_, v___x_8534_);
if (v___x_8583_ == 0)
{
v___y_8564_ = v___y_8581_;
goto v___jp_8563_;
}
else
{
uint8_t v___x_8584_;
v___x_8584_ = 7;
v___y_8516_ = v___x_8584_;
goto v___jp_8515_;
}
}
else
{
v___y_8564_ = v___x_8532_;
goto v___jp_8563_;
}
}
}
v___jp_8422_:
{
uint64_t v___x_8425_; uint64_t v___x_8426_; uint64_t v___x_8427_; uint64_t v___x_8428_;
v___x_8425_ = lean_uint32_to_uint64(v___y_8423_);
v___x_8426_ = lean_uint32_to_uint64(v___y_8424_);
v___x_8427_ = lean_uint64_shift_left(v___x_8426_, v___x_8421_);
v___x_8428_ = lean_uint64_lor(v___x_8425_, v___x_8427_);
return v___x_8428_;
}
v___jp_8429_:
{
uint32_t v___x_8431_; uint8_t v___x_8432_;
v___x_8431_ = 4294967294;
v___x_8432_ = lean_uint32_dec_le(v_entryCount_8417_, v___x_8431_);
if (v___x_8432_ == 0)
{
uint32_t v___x_8433_;
v___x_8433_ = 4294967295;
v___y_8423_ = v___y_8430_;
v___y_8424_ = v___x_8433_;
goto v___jp_8422_;
}
else
{
uint32_t v___x_8434_; uint32_t v___x_8435_;
v___x_8434_ = 1;
v___x_8435_ = lean_uint32_add(v_entryCount_8417_, v___x_8434_);
v___y_8423_ = v___y_8430_;
v___y_8424_ = v___x_8435_;
goto v___jp_8422_;
}
}
v___jp_8436_:
{
if (v___y_8437_ == 0)
{
v___y_8423_ = v___y_8438_;
v___y_8424_ = v_entryCount_8417_;
goto v___jp_8422_;
}
else
{
v___y_8430_ = v___y_8438_;
goto v___jp_8429_;
}
}
v___jp_8439_:
{
if (v___y_8445_ == 0)
{
if (v___y_8442_ == 0)
{
uint32_t v___x_8447_; uint32_t v___x_8448_;
v___x_8447_ = 2051;
v___x_8448_ = lean_uint32_lor(v___x_8447_, v___y_8443_);
v___y_8423_ = v___x_8448_;
v___y_8424_ = v_entryCount_8417_;
goto v___jp_8422_;
}
else
{
if (v___y_8441_ == 0)
{
if (v___y_8440_ == 0)
{
if (v___y_8446_ == 0)
{
uint32_t v___x_8449_; uint32_t v___x_8450_;
v___x_8449_ = 4;
v___x_8450_ = lean_uint32_lor(v___x_8449_, v___y_8443_);
v___y_8423_ = v___x_8450_;
v___y_8424_ = v_entryCount_8417_;
goto v___jp_8422_;
}
else
{
uint32_t v___x_8451_; uint32_t v___x_8452_;
v___x_8451_ = 260;
v___x_8452_ = lean_uint32_lor(v___x_8451_, v___y_8443_);
v___y_8423_ = v___x_8452_;
v___y_8424_ = v_entryCount_8417_;
goto v___jp_8422_;
}
}
else
{
if (v___y_8444_ == 0)
{
uint32_t v___x_8453_;
v___x_8453_ = 257;
v___y_8430_ = v___x_8453_;
goto v___jp_8429_;
}
else
{
uint32_t v___x_8454_;
v___x_8454_ = 1281;
v___y_8430_ = v___x_8454_;
goto v___jp_8429_;
}
}
}
else
{
uint32_t v___x_8455_;
v___x_8455_ = 769;
v___y_8437_ = v___y_8440_;
v___y_8438_ = v___x_8455_;
goto v___jp_8436_;
}
}
}
else
{
uint32_t v___x_8456_; uint32_t v___x_8457_;
v___x_8456_ = 2;
v___x_8457_ = lean_uint32_lor(v___x_8456_, v___y_8443_);
if (v___y_8442_ == 0)
{
v___y_8423_ = v___x_8457_;
v___y_8424_ = v_entryCount_8417_;
goto v___jp_8422_;
}
else
{
v___y_8437_ = v___y_8440_;
v___y_8438_ = v___x_8457_;
goto v___jp_8436_;
}
}
}
v___jp_8458_:
{
uint8_t v___x_8466_; uint8_t v___x_8467_;
v___x_8466_ = 2;
v___x_8467_ = lean_uint8_dec_eq(v_normalizedAction_8419_, v___x_8466_);
if (v___x_8467_ == 0)
{
uint8_t v___x_8468_; uint8_t v___x_8469_;
v___x_8468_ = 3;
v___x_8469_ = lean_uint8_dec_eq(v_normalizedAction_8419_, v___x_8468_);
if (v___x_8469_ == 0)
{
uint8_t v___x_8470_; uint8_t v___x_8471_;
v___x_8470_ = 8;
v___x_8471_ = lean_uint8_dec_eq(v_normalizedAction_8419_, v___x_8470_);
v___y_8440_ = v___y_8465_;
v___y_8441_ = v___y_8459_;
v___y_8442_ = v___y_8460_;
v___y_8443_ = v___y_8462_;
v___y_8444_ = v___y_8464_;
v___y_8445_ = v___y_8463_;
v___y_8446_ = v___x_8471_;
goto v___jp_8439_;
}
else
{
v___y_8440_ = v___y_8465_;
v___y_8441_ = v___y_8459_;
v___y_8442_ = v___y_8460_;
v___y_8443_ = v___y_8462_;
v___y_8444_ = v___y_8464_;
v___y_8445_ = v___y_8463_;
v___y_8446_ = v___y_8461_;
goto v___jp_8439_;
}
}
else
{
v___y_8440_ = v___y_8465_;
v___y_8441_ = v___y_8459_;
v___y_8442_ = v___y_8460_;
v___y_8443_ = v___y_8462_;
v___y_8444_ = v___y_8464_;
v___y_8445_ = v___y_8463_;
v___y_8446_ = v___y_8461_;
goto v___jp_8439_;
}
}
v___jp_8472_:
{
uint8_t v___x_8478_; uint8_t v_isOpenThink_8479_; uint8_t v___x_8480_; uint8_t v___x_8481_;
v___x_8478_ = 4;
v_isOpenThink_8479_ = lean_uint8_dec_eq(v_normalizedAction_8419_, v___x_8478_);
v___x_8480_ = 5;
v___x_8481_ = lean_uint8_dec_eq(v_normalizedAction_8419_, v___x_8480_);
if (v___x_8481_ == 0)
{
uint8_t v___x_8482_; uint8_t v___x_8483_;
v___x_8482_ = 6;
v___x_8483_ = lean_uint8_dec_eq(v_normalizedAction_8419_, v___x_8482_);
if (v___x_8483_ == 0)
{
uint8_t v___x_8484_; uint8_t v___x_8485_;
v___x_8484_ = 7;
v___x_8485_ = lean_uint8_dec_eq(v_normalizedAction_8419_, v___x_8484_);
if (v___x_8485_ == 0)
{
uint8_t v___x_8486_; uint8_t v___x_8487_;
v___x_8486_ = 9;
v___x_8487_ = lean_uint8_dec_eq(v_normalizedAction_8419_, v___x_8486_);
if (v___x_8487_ == 0)
{
uint8_t v___x_8488_; uint8_t v___x_8489_;
v___x_8488_ = 10;
v___x_8489_ = lean_uint8_dec_eq(v_normalizedAction_8419_, v___x_8488_);
v___y_8459_ = v_isOpenThink_8479_;
v___y_8460_ = v___y_8477_;
v___y_8461_ = v___y_8473_;
v___y_8462_ = v___y_8474_;
v___y_8463_ = v___y_8476_;
v___y_8464_ = v___y_8475_;
v___y_8465_ = v___x_8489_;
goto v___jp_8458_;
}
else
{
v___y_8459_ = v_isOpenThink_8479_;
v___y_8460_ = v___y_8477_;
v___y_8461_ = v___y_8473_;
v___y_8462_ = v___y_8474_;
v___y_8463_ = v___y_8476_;
v___y_8464_ = v___y_8475_;
v___y_8465_ = v___y_8473_;
goto v___jp_8458_;
}
}
else
{
v___y_8459_ = v_isOpenThink_8479_;
v___y_8460_ = v___y_8477_;
v___y_8461_ = v___y_8473_;
v___y_8462_ = v___y_8474_;
v___y_8463_ = v___y_8476_;
v___y_8464_ = v___y_8475_;
v___y_8465_ = v___y_8473_;
goto v___jp_8458_;
}
}
else
{
v___y_8459_ = v_isOpenThink_8479_;
v___y_8460_ = v___y_8477_;
v___y_8461_ = v___y_8473_;
v___y_8462_ = v___y_8474_;
v___y_8463_ = v___y_8476_;
v___y_8464_ = v___y_8475_;
v___y_8465_ = v___y_8473_;
goto v___jp_8458_;
}
}
else
{
v___y_8459_ = v_isOpenThink_8479_;
v___y_8460_ = v___y_8477_;
v___y_8461_ = v___y_8473_;
v___y_8462_ = v___y_8474_;
v___y_8463_ = v___y_8476_;
v___y_8464_ = v___y_8475_;
v___y_8465_ = v___y_8473_;
goto v___jp_8458_;
}
}
v___jp_8490_:
{
uint8_t v_isDuplicate_8495_;
v_isDuplicate_8495_ = lean_uint64_dec_le(v_incomingSeq_8416_, v_lastAppliedSeq_8415_);
if (v_isDuplicate_8495_ == 0)
{
uint64_t v___x_8496_; uint64_t v___x_8497_; uint8_t v___x_8498_;
v___x_8496_ = lean_uint64_sub(v_incomingSeq_8416_, v_lastAppliedSeq_8415_);
v___x_8497_ = 1ULL;
v___x_8498_ = lean_uint64_dec_eq(v___x_8496_, v___x_8497_);
v___y_8473_ = v___y_8492_;
v___y_8474_ = v___y_8494_;
v___y_8475_ = v___y_8493_;
v___y_8476_ = v_isDuplicate_8495_;
v___y_8477_ = v___x_8498_;
goto v___jp_8472_;
}
else
{
v___y_8473_ = v___y_8492_;
v___y_8474_ = v___y_8494_;
v___y_8475_ = v___y_8493_;
v___y_8476_ = v_isDuplicate_8495_;
v___y_8477_ = v___y_8491_;
goto v___jp_8472_;
}
}
v___jp_8499_:
{
uint8_t v___x_8502_; uint8_t v___x_8503_;
v___x_8502_ = 0;
v___x_8503_ = lean_uint8_dec_eq(v___y_8500_, v___x_8502_);
if (v___x_8503_ == 0)
{
uint32_t v___x_8504_; uint32_t v___x_8505_; uint64_t v___x_8506_; uint64_t v___x_8507_; uint64_t v___x_8508_; uint64_t v___x_8509_;
v___x_8504_ = lean_uint8_to_uint32(v___y_8500_);
v___x_8505_ = lean_uint32_lor(v___x_8504_, v___y_8501_);
v___x_8506_ = lean_uint32_to_uint64(v___x_8505_);
v___x_8507_ = lean_uint32_to_uint64(v_entryCount_8417_);
v___x_8508_ = lean_uint64_shift_left(v___x_8507_, v___x_8421_);
v___x_8509_ = lean_uint64_lor(v___x_8506_, v___x_8508_);
return v___x_8509_;
}
else
{
uint8_t v___x_8510_; uint8_t v___x_8511_; uint8_t v___x_8512_;
v___x_8510_ = 0;
v___x_8511_ = 1;
v___x_8512_ = lean_uint8_dec_eq(v_thinkingOpen_8418_, v___x_8511_);
if (v___x_8512_ == 0)
{
uint32_t v___x_8513_;
v___x_8513_ = 0;
v___y_8491_ = v___x_8510_;
v___y_8492_ = v___x_8503_;
v___y_8493_ = v___x_8512_;
v___y_8494_ = v___x_8513_;
goto v___jp_8490_;
}
else
{
uint32_t v___x_8514_;
v___x_8514_ = 512;
v___y_8491_ = v___x_8510_;
v___y_8492_ = v___x_8503_;
v___y_8493_ = v___x_8512_;
v___y_8494_ = v___x_8514_;
goto v___jp_8490_;
}
}
}
v___jp_8515_:
{
uint8_t v___x_8517_; uint8_t v___x_8518_;
v___x_8517_ = 1;
v___x_8518_ = lean_uint8_dec_eq(v_thinkingOpen_8418_, v___x_8517_);
if (v___x_8518_ == 0)
{
uint32_t v___x_8519_;
v___x_8519_ = 0;
v___y_8500_ = v___y_8516_;
v___y_8501_ = v___x_8519_;
goto v___jp_8499_;
}
else
{
uint32_t v___x_8520_;
v___x_8520_ = 512;
v___y_8500_ = v___y_8516_;
v___y_8501_ = v___x_8520_;
goto v___jp_8499_;
}
}
v___jp_8521_:
{
uint8_t v___x_8522_;
v___x_8522_ = lean_uint64_dec_le(v___x_8421_, v_outCap_8413_);
if (v___x_8522_ == 0)
{
uint8_t v___x_8523_;
v___x_8523_ = 5;
v___y_8516_ = v___x_8523_;
goto v___jp_8515_;
}
else
{
uint8_t v___x_8524_;
v___x_8524_ = 0;
v___y_8516_ = v___x_8524_;
goto v___jp_8515_;
}
}
v___jp_8525_:
{
uint8_t v___x_8526_;
v___x_8526_ = lean_uint64_dec_le(v_outCap_8413_, v_inPtr_8410_);
if (v___x_8526_ == 0)
{
uint8_t v___x_8527_;
v___x_8527_ = 9;
v___y_8516_ = v___x_8527_;
goto v___jp_8515_;
}
else
{
uint64_t v___x_8528_; uint8_t v___x_8529_;
v___x_8528_ = lean_uint64_sub(v_inPtr_8410_, v_outCap_8413_);
v___x_8529_ = lean_uint64_dec_le(v_outPtr_8412_, v___x_8528_);
if (v___x_8529_ == 0)
{
uint8_t v___x_8530_;
v___x_8530_ = 9;
v___y_8516_ = v___x_8530_;
goto v___jp_8515_;
}
else
{
goto v___jp_8521_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_placement_merge_step(uint64_t v_curRev_8739_, uint64_t v_incRev_8740_, uint32_t v_pendingOpId_8741_, uint32_t v_ackOpId_8742_, uint8_t v_sourceKind_8743_, uint8_t v_hasPlacement_8744_){
_start:
{
uint32_t v___y_8746_; uint32_t v___y_8747_; uint32_t v___y_8754_; uint32_t v___y_8755_; uint32_t v___y_8756_; uint32_t v___y_8772_; uint32_t v___y_8773_; uint32_t v___y_8779_; uint32_t v___y_8785_; uint8_t v___x_8788_; uint8_t v___x_8789_;
v___x_8788_ = 3;
v___x_8789_ = lean_uint8_dec_le(v_sourceKind_8743_, v___x_8788_);
if (v___x_8789_ == 0)
{
uint32_t v___x_8790_;
v___x_8790_ = 2;
v___y_8779_ = v___x_8790_;
goto v___jp_8778_;
}
else
{
uint8_t v___x_8791_; uint8_t v___x_8792_;
v___x_8791_ = 2;
v___x_8792_ = lean_uint8_dec_eq(v_sourceKind_8743_, v___x_8791_);
if (v___x_8792_ == 0)
{
uint8_t v___x_8793_;
v___x_8793_ = lean_uint8_dec_eq(v_sourceKind_8743_, v___x_8788_);
if (v___x_8793_ == 0)
{
uint8_t v___x_8794_; uint8_t v___x_8795_;
v___x_8794_ = 1;
v___x_8795_ = lean_uint8_dec_eq(v_hasPlacement_8744_, v___x_8794_);
if (v___x_8795_ == 0)
{
uint32_t v___x_8796_;
v___x_8796_ = 3;
v___y_8779_ = v___x_8796_;
goto v___jp_8778_;
}
else
{
uint32_t v___x_8797_; uint8_t v___x_8798_;
v___x_8797_ = 0;
v___x_8798_ = lean_uint32_dec_eq(v_pendingOpId_8741_, v___x_8797_);
if (v___x_8798_ == 0)
{
uint8_t v___x_8799_;
v___x_8799_ = lean_uint64_dec_lt(v_curRev_8739_, v_incRev_8740_);
if (v___x_8799_ == 0)
{
uint8_t v___x_8800_;
v___x_8800_ = lean_uint8_dec_eq(v_sourceKind_8743_, v___x_8794_);
if (v___x_8800_ == 0)
{
uint32_t v___x_8801_;
v___x_8801_ = 5;
v___y_8779_ = v___x_8801_;
goto v___jp_8778_;
}
else
{
uint8_t v___x_8802_;
v___x_8802_ = lean_uint32_dec_eq(v_ackOpId_8742_, v_pendingOpId_8741_);
if (v___x_8802_ == 0)
{
uint32_t v___x_8803_;
v___x_8803_ = 5;
v___y_8779_ = v___x_8803_;
goto v___jp_8778_;
}
else
{
uint8_t v___x_8804_;
v___x_8804_ = lean_uint64_dec_le(v_curRev_8739_, v_incRev_8740_);
if (v___x_8804_ == 0)
{
uint32_t v___x_8805_;
v___x_8805_ = 5;
v___y_8779_ = v___x_8805_;
goto v___jp_8778_;
}
else
{
uint32_t v___x_8806_;
v___x_8806_ = 1793;
v___y_8779_ = v___x_8806_;
goto v___jp_8778_;
}
}
}
}
else
{
uint8_t v___x_8807_; uint8_t v___x_8808_;
v___x_8807_ = 0;
v___x_8808_ = lean_uint8_dec_eq(v_sourceKind_8743_, v___x_8807_);
if (v___x_8808_ == 0)
{
uint8_t v___x_8809_;
v___x_8809_ = lean_uint8_dec_eq(v_sourceKind_8743_, v___x_8794_);
if (v___x_8809_ == 0)
{
uint32_t v___x_8810_;
v___x_8810_ = 1793;
v___y_8779_ = v___x_8810_;
goto v___jp_8778_;
}
else
{
uint8_t v___x_8811_;
v___x_8811_ = lean_uint32_dec_lt(v_ackOpId_8742_, v_pendingOpId_8741_);
if (v___x_8811_ == 0)
{
uint32_t v___x_8812_;
v___x_8812_ = 1793;
v___y_8779_ = v___x_8812_;
goto v___jp_8778_;
}
else
{
uint32_t v___x_8813_;
v___x_8813_ = 1281;
v___y_8779_ = v___x_8813_;
goto v___jp_8778_;
}
}
}
else
{
uint32_t v___x_8814_;
v___x_8814_ = 1281;
v___y_8779_ = v___x_8814_;
goto v___jp_8778_;
}
}
}
else
{
uint8_t v___x_8815_;
v___x_8815_ = lean_uint8_dec_eq(v_sourceKind_8743_, v___x_8794_);
if (v___x_8815_ == 0)
{
uint8_t v___x_8816_;
v___x_8816_ = lean_uint64_dec_le(v_curRev_8739_, v_incRev_8740_);
if (v___x_8816_ == 0)
{
uint32_t v___x_8817_;
v___x_8817_ = 4;
v___y_8779_ = v___x_8817_;
goto v___jp_8778_;
}
else
{
uint8_t v___x_8818_;
v___x_8818_ = lean_uint64_dec_lt(v_curRev_8739_, v_incRev_8740_);
if (v___x_8818_ == 0)
{
v___y_8785_ = v___x_8797_;
goto v___jp_8784_;
}
else
{
uint32_t v___x_8819_;
v___x_8819_ = 1024;
v___y_8785_ = v___x_8819_;
goto v___jp_8784_;
}
}
}
else
{
uint8_t v___x_8820_;
v___x_8820_ = lean_uint64_dec_le(v_curRev_8739_, v_incRev_8740_);
if (v___x_8820_ == 0)
{
uint32_t v___x_8821_;
v___x_8821_ = 4;
v___y_8779_ = v___x_8821_;
goto v___jp_8778_;
}
else
{
uint32_t v___x_8822_;
v___x_8822_ = 1281;
v___y_8779_ = v___x_8822_;
goto v___jp_8778_;
}
}
}
}
}
else
{
uint32_t v___x_8823_; uint8_t v___x_8824_;
v___x_8823_ = 0;
v___x_8824_ = lean_uint32_dec_eq(v_pendingOpId_8741_, v___x_8823_);
if (v___x_8824_ == 0)
{
uint8_t v___x_8825_;
v___x_8825_ = lean_uint32_dec_eq(v_ackOpId_8742_, v_pendingOpId_8741_);
if (v___x_8825_ == 0)
{
uint32_t v___x_8826_;
v___x_8826_ = 6;
v___y_8779_ = v___x_8826_;
goto v___jp_8778_;
}
else
{
uint32_t v___x_8827_;
v___x_8827_ = 1793;
v___y_8779_ = v___x_8827_;
goto v___jp_8778_;
}
}
else
{
uint32_t v___x_8828_;
v___x_8828_ = 6;
v___y_8779_ = v___x_8828_;
goto v___jp_8778_;
}
}
}
else
{
uint8_t v___x_8829_; uint8_t v___x_8830_;
v___x_8829_ = 1;
v___x_8830_ = lean_uint8_dec_eq(v_hasPlacement_8744_, v___x_8829_);
if (v___x_8830_ == 0)
{
uint32_t v___x_8831_;
v___x_8831_ = 3;
v___y_8779_ = v___x_8831_;
goto v___jp_8778_;
}
else
{
uint32_t v___x_8832_; uint8_t v___x_8833_;
v___x_8832_ = 0;
v___x_8833_ = lean_uint32_dec_eq(v_ackOpId_8742_, v___x_8832_);
if (v___x_8833_ == 0)
{
uint32_t v___x_8834_;
v___x_8834_ = 1281;
v___y_8779_ = v___x_8834_;
goto v___jp_8778_;
}
else
{
uint32_t v___x_8835_;
v___x_8835_ = 3;
v___y_8779_ = v___x_8835_;
goto v___jp_8778_;
}
}
}
}
v___jp_8745_:
{
uint64_t v___x_8748_; uint64_t v___x_8749_; uint64_t v___x_8750_; uint64_t v___x_8751_; uint64_t v___x_8752_;
v___x_8748_ = lean_uint32_to_uint64(v___y_8746_);
v___x_8749_ = lean_uint32_to_uint64(v___y_8747_);
v___x_8750_ = 32ULL;
v___x_8751_ = lean_uint64_shift_left(v___x_8749_, v___x_8750_);
v___x_8752_ = lean_uint64_lor(v___x_8748_, v___x_8751_);
return v___x_8752_;
}
v___jp_8753_:
{
uint8_t v___x_8757_; uint8_t v___x_8758_;
v___x_8757_ = 3;
v___x_8758_ = lean_uint8_dec_le(v_sourceKind_8743_, v___x_8757_);
if (v___x_8758_ == 0)
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8755_;
goto v___jp_8745_;
}
else
{
uint8_t v___x_8759_; uint8_t v___x_8760_;
v___x_8759_ = 2;
v___x_8760_ = lean_uint8_dec_eq(v_sourceKind_8743_, v___x_8759_);
if (v___x_8760_ == 0)
{
uint8_t v___x_8761_;
v___x_8761_ = lean_uint8_dec_eq(v_sourceKind_8743_, v___x_8757_);
if (v___x_8761_ == 0)
{
uint8_t v___x_8762_; uint8_t v___x_8763_;
v___x_8762_ = 1;
v___x_8763_ = lean_uint8_dec_eq(v_hasPlacement_8744_, v___x_8762_);
if (v___x_8763_ == 0)
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8755_;
goto v___jp_8745_;
}
else
{
uint32_t v___x_8764_; uint8_t v___x_8765_;
v___x_8764_ = 0;
v___x_8765_ = lean_uint32_dec_eq(v_pendingOpId_8741_, v___x_8764_);
if (v___x_8765_ == 0)
{
uint8_t v___x_8766_;
v___x_8766_ = lean_uint64_dec_lt(v_curRev_8739_, v_incRev_8740_);
if (v___x_8766_ == 0)
{
uint8_t v___x_8767_;
v___x_8767_ = lean_uint8_dec_eq(v_sourceKind_8743_, v___x_8762_);
if (v___x_8767_ == 0)
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8755_;
goto v___jp_8745_;
}
else
{
uint8_t v___x_8768_;
v___x_8768_ = lean_uint32_dec_eq(v_ackOpId_8742_, v_pendingOpId_8741_);
if (v___x_8768_ == 0)
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8755_;
goto v___jp_8745_;
}
else
{
uint8_t v___x_8769_;
v___x_8769_ = lean_uint64_dec_le(v_curRev_8739_, v_incRev_8740_);
if (v___x_8769_ == 0)
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8755_;
goto v___jp_8745_;
}
else
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8756_;
goto v___jp_8745_;
}
}
}
}
else
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8756_;
goto v___jp_8745_;
}
}
else
{
uint8_t v___x_8770_;
v___x_8770_ = lean_uint64_dec_le(v_curRev_8739_, v_incRev_8740_);
if (v___x_8770_ == 0)
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8755_;
goto v___jp_8745_;
}
else
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8756_;
goto v___jp_8745_;
}
}
}
}
else
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8755_;
goto v___jp_8745_;
}
}
else
{
v___y_8746_ = v___y_8754_;
v___y_8747_ = v___y_8755_;
goto v___jp_8745_;
}
}
}
v___jp_8771_:
{
uint64_t v___x_8774_; uint8_t v___x_8775_;
v___x_8774_ = 4294967295ULL;
v___x_8775_ = lean_uint64_dec_le(v_incRev_8740_, v___x_8774_);
if (v___x_8775_ == 0)
{
uint32_t v___x_8776_;
v___x_8776_ = 4294967295;
v___y_8754_ = v___y_8772_;
v___y_8755_ = v___y_8773_;
v___y_8756_ = v___x_8776_;
goto v___jp_8753_;
}
else
{
uint32_t v___x_8777_;
v___x_8777_ = lean_uint64_to_uint32(v_incRev_8740_);
v___y_8754_ = v___y_8772_;
v___y_8755_ = v___y_8773_;
v___y_8756_ = v___x_8777_;
goto v___jp_8753_;
}
}
v___jp_8778_:
{
uint64_t v___x_8780_; uint8_t v___x_8781_;
v___x_8780_ = 4294967295ULL;
v___x_8781_ = lean_uint64_dec_le(v_curRev_8739_, v___x_8780_);
if (v___x_8781_ == 0)
{
uint32_t v___x_8782_;
v___x_8782_ = 4294967295;
v___y_8772_ = v___y_8779_;
v___y_8773_ = v___x_8782_;
goto v___jp_8771_;
}
else
{
uint32_t v___x_8783_;
v___x_8783_ = lean_uint64_to_uint32(v_curRev_8739_);
v___y_8772_ = v___y_8779_;
v___y_8773_ = v___x_8783_;
goto v___jp_8771_;
}
}
v___jp_8784_:
{
uint32_t v___x_8786_; uint32_t v___x_8787_;
v___x_8786_ = 257;
v___x_8787_ = lean_uint32_lor(v___x_8786_, v___y_8785_);
v___y_8779_ = v___x_8787_;
goto v___jp_8778_;
}
}
}

LEAN_EXPORT uint32_t orb_proxy_sse_scan_step(uint8_t v_lineKind_8850_, uint8_t v_hasDoneToken_8851_, uint8_t v_inThinkTag_8852_, uint8_t v_nextStartsThink_8853_, uint8_t v_nextEndsThink_8854_, uint8_t v_hasNonEmptyContent_8855_){
_start:
{
uint32_t v___y_8857_; uint32_t v___y_8858_; uint8_t v___x_8862_; uint32_t v___y_8864_; uint8_t v___x_8872_; uint32_t v___y_8874_;
v___x_8862_ = 1;
v___x_8872_ = lean_uint8_dec_eq(v_inThinkTag_8852_, v___x_8862_);
if (v___x_8872_ == 0)
{
uint32_t v___x_8886_;
v___x_8886_ = 0;
v___y_8874_ = v___x_8886_;
goto v___jp_8873_;
}
else
{
uint32_t v___x_8887_;
v___x_8887_ = 512;
v___y_8874_ = v___x_8887_;
goto v___jp_8873_;
}
v___jp_8856_:
{
uint32_t v___x_8859_; uint32_t v___x_8860_; uint32_t v___x_8861_;
v___x_8859_ = 2;
v___x_8860_ = lean_uint32_lor(v___x_8859_, v___y_8858_);
v___x_8861_ = lean_uint32_lor(v___x_8860_, v___y_8857_);
return v___x_8861_;
}
v___jp_8863_:
{
uint8_t v___x_8865_;
v___x_8865_ = lean_uint8_dec_eq(v_hasNonEmptyContent_8855_, v___x_8862_);
if (v___x_8865_ == 0)
{
uint32_t v___x_8866_;
v___x_8866_ = 0;
v___y_8857_ = v___y_8864_;
v___y_8858_ = v___x_8866_;
goto v___jp_8856_;
}
else
{
uint32_t v___x_8867_;
v___x_8867_ = 256;
v___y_8857_ = v___y_8864_;
v___y_8858_ = v___x_8867_;
goto v___jp_8856_;
}
}
v___jp_8868_:
{
uint32_t v___x_8869_;
v___x_8869_ = 0;
v___y_8864_ = v___x_8869_;
goto v___jp_8863_;
}
v___jp_8870_:
{
uint32_t v___x_8871_;
v___x_8871_ = 512;
v___y_8864_ = v___x_8871_;
goto v___jp_8863_;
}
v___jp_8873_:
{
uint8_t v___x_8875_; uint8_t v___x_8876_;
v___x_8875_ = 0;
v___x_8876_ = lean_uint8_dec_eq(v_lineKind_8850_, v___x_8875_);
if (v___x_8876_ == 0)
{
uint8_t v___x_8877_; uint8_t v___x_8878_;
v___x_8877_ = 2;
v___x_8878_ = lean_uint8_dec_eq(v_lineKind_8850_, v___x_8877_);
if (v___x_8878_ == 0)
{
uint32_t v___x_8879_; uint32_t v___x_8880_;
v___x_8879_ = 1;
v___x_8880_ = lean_uint32_lor(v___x_8879_, v___y_8874_);
return v___x_8880_;
}
else
{
uint8_t v___x_8881_;
v___x_8881_ = lean_uint8_dec_eq(v_hasDoneToken_8851_, v___x_8862_);
if (v___x_8881_ == 0)
{
uint8_t v___x_8882_;
v___x_8882_ = lean_uint8_dec_eq(v_nextEndsThink_8854_, v___x_8862_);
if (v___x_8882_ == 0)
{
uint8_t v___x_8883_;
v___x_8883_ = lean_uint8_dec_eq(v_nextStartsThink_8853_, v___x_8862_);
if (v___x_8883_ == 0)
{
if (v___x_8872_ == 0)
{
goto v___jp_8868_;
}
else
{
goto v___jp_8870_;
}
}
else
{
goto v___jp_8870_;
}
}
else
{
goto v___jp_8868_;
}
}
else
{
uint32_t v___x_8884_; uint32_t v___x_8885_;
v___x_8884_ = 3;
v___x_8885_ = lean_uint32_lor(v___x_8884_, v___y_8874_);
return v___x_8885_;
}
}
}
else
{
return v___y_8874_;
}
}
}
}

LEAN_EXPORT uint64_t orb_stream_repetition_step(uint8_t v_cancelledOrExpired_8946_, uint8_t v_collisionDetected_8947_, uint32_t v_startPos_8948_, uint32_t v_prevEnd_8949_, uint32_t v_candidateLen_8950_, uint32_t v_prevCount_8951_, uint32_t v_requiredRepeats_8952_, uint64_t v_comparisons_8953_, uint64_t v_comparisonBudget_8954_){
_start:
{
uint32_t v___y_8956_; uint32_t v___y_8957_; uint32_t v___y_8958_; uint32_t v___y_8966_; uint32_t v___y_8967_; uint8_t v___x_8977_; uint8_t v___x_8978_;
v___x_8977_ = 1;
v___x_8978_ = lean_uint8_dec_eq(v_cancelledOrExpired_8946_, v___x_8977_);
if (v___x_8978_ == 0)
{
uint8_t v___x_8979_;
v___x_8979_ = lean_uint8_dec_eq(v_collisionDetected_8947_, v___x_8977_);
if (v___x_8979_ == 0)
{
uint8_t v___x_8980_;
v___x_8980_ = lean_uint64_dec_lt(v_comparisonBudget_8954_, v_comparisons_8953_);
if (v___x_8980_ == 0)
{
uint32_t v___x_8981_; uint8_t v___x_8982_;
v___x_8981_ = 0;
v___x_8982_ = lean_uint32_dec_eq(v_candidateLen_8950_, v___x_8981_);
if (v___x_8982_ == 0)
{
uint32_t v___x_8983_; uint8_t v___x_8984_;
v___x_8983_ = 2;
v___x_8984_ = lean_uint32_dec_lt(v_requiredRepeats_8952_, v___x_8983_);
if (v___x_8984_ == 0)
{
uint8_t v___x_8985_;
v___x_8985_ = lean_uint32_dec_lt(v_startPos_8948_, v_prevEnd_8949_);
if (v___x_8985_ == 0)
{
uint64_t v___x_8986_; uint64_t v___x_8987_; uint64_t v___x_8988_; uint64_t v___x_8989_; uint8_t v_contiguous_8990_; uint32_t v___y_8992_;
v___x_8986_ = lean_uint32_to_uint64(v_startPos_8948_);
v___x_8987_ = lean_uint32_to_uint64(v_prevEnd_8949_);
v___x_8988_ = lean_uint32_to_uint64(v_candidateLen_8950_);
v___x_8989_ = lean_uint64_add(v___x_8987_, v___x_8988_);
v_contiguous_8990_ = lean_uint64_dec_le(v___x_8986_, v___x_8989_);
if (v_contiguous_8990_ == 0)
{
uint32_t v___x_8994_;
v___x_8994_ = 1;
v___y_8992_ = v___x_8994_;
goto v___jp_8991_;
}
else
{
uint32_t v___x_8995_; uint8_t v___x_8996_;
v___x_8995_ = 4294967295;
v___x_8996_ = lean_uint32_dec_lt(v_prevCount_8951_, v___x_8995_);
if (v___x_8996_ == 0)
{
v___y_8992_ = v___x_8995_;
goto v___jp_8991_;
}
else
{
uint32_t v___x_8997_; uint32_t v___x_8998_;
v___x_8997_ = 1;
v___x_8998_ = lean_uint32_add(v_prevCount_8951_, v___x_8997_);
v___y_8992_ = v___x_8998_;
goto v___jp_8991_;
}
}
v___jp_8991_:
{
if (v_contiguous_8990_ == 0)
{
uint32_t v___x_8993_;
v___x_8993_ = 512;
v___y_8966_ = v___y_8992_;
v___y_8967_ = v___x_8993_;
goto v___jp_8965_;
}
else
{
v___y_8966_ = v___y_8992_;
v___y_8967_ = v___x_8981_;
goto v___jp_8965_;
}
}
}
else
{
uint64_t v___x_8999_; uint64_t v___x_9000_; uint64_t v___x_9001_;
v___x_8999_ = lean_uint32_to_uint64(v_prevCount_8951_);
v___x_9000_ = 32ULL;
v___x_9001_ = lean_uint64_shift_left(v___x_8999_, v___x_9000_);
return v___x_9001_;
}
}
else
{
goto v___jp_8971_;
}
}
else
{
goto v___jp_8971_;
}
}
else
{
goto v___jp_8971_;
}
}
else
{
goto v___jp_8971_;
}
}
else
{
goto v___jp_8971_;
}
v___jp_8955_:
{
uint32_t v_lo32_8959_; uint64_t v___x_8960_; uint64_t v___x_8961_; uint64_t v___x_8962_; uint64_t v___x_8963_; uint64_t v___x_8964_;
v_lo32_8959_ = lean_uint32_lor(v___y_8958_, v___y_8957_);
v___x_8960_ = lean_uint32_to_uint64(v_lo32_8959_);
v___x_8961_ = lean_uint32_to_uint64(v___y_8956_);
v___x_8962_ = 32ULL;
v___x_8963_ = lean_uint64_shift_left(v___x_8961_, v___x_8962_);
v___x_8964_ = lean_uint64_lor(v___x_8960_, v___x_8963_);
return v___x_8964_;
}
v___jp_8965_:
{
uint8_t v_hit_8968_;
v_hit_8968_ = lean_uint32_dec_le(v_requiredRepeats_8952_, v___y_8966_);
if (v_hit_8968_ == 0)
{
uint32_t v___x_8969_;
v___x_8969_ = 1;
v___y_8956_ = v___y_8966_;
v___y_8957_ = v___y_8967_;
v___y_8958_ = v___x_8969_;
goto v___jp_8955_;
}
else
{
uint32_t v___x_8970_;
v___x_8970_ = 259;
v___y_8956_ = v___y_8966_;
v___y_8957_ = v___y_8967_;
v___y_8958_ = v___x_8970_;
goto v___jp_8955_;
}
}
v___jp_8971_:
{
uint64_t v___x_8972_; uint64_t v___x_8973_; uint64_t v___x_8974_; uint64_t v___x_8975_; uint64_t v___x_8976_;
v___x_8972_ = 2ULL;
v___x_8973_ = lean_uint32_to_uint64(v_prevCount_8951_);
v___x_8974_ = 32ULL;
v___x_8975_ = lean_uint64_shift_left(v___x_8973_, v___x_8974_);
v___x_8976_ = lean_uint64_lor(v___x_8972_, v___x_8975_);
return v___x_8976_;
}
}
}

LEAN_EXPORT uint64_t orb_http_rate_limit_classify_step(uint32_t v_httpStatus_9022_, uint8_t v_hasQuotaBodyHint_9023_, uint8_t v_hasAuthFailureHint_9024_, uint64_t v_retryAfterSecs_9025_, uint64_t v_maxCooldownSecs_9026_){
_start:
{
uint32_t v___y_9028_; uint32_t v___y_9029_; uint32_t v___y_9030_; uint32_t v___y_9040_; uint32_t v___y_9041_; uint32_t v___y_9044_; uint32_t v___y_9045_; uint32_t v___y_9046_; uint32_t v___y_9054_; uint32_t v___y_9055_; uint64_t v___y_9056_; uint64_t v___y_9062_; uint32_t v___y_9063_; uint32_t v___y_9064_; uint64_t v___y_9065_; uint64_t v___y_9068_; uint64_t v___y_9069_; uint32_t v___y_9070_; uint32_t v___y_9071_; uint64_t v___y_9072_; uint64_t v___y_9075_; uint32_t v___y_9076_; uint32_t v___y_9077_; uint64_t v___y_9078_; uint32_t v___y_9084_; uint32_t v___x_9107_; uint8_t v___x_9108_;
v___x_9107_ = 429;
v___x_9108_ = lean_uint32_dec_eq(v_httpStatus_9022_, v___x_9107_);
if (v___x_9108_ == 0)
{
uint32_t v___x_9109_; uint8_t v___x_9110_;
v___x_9109_ = 402;
v___x_9110_ = lean_uint32_dec_eq(v_httpStatus_9022_, v___x_9109_);
if (v___x_9110_ == 0)
{
uint32_t v___x_9111_; uint8_t v___x_9112_;
v___x_9111_ = 401;
v___x_9112_ = lean_uint32_dec_eq(v_httpStatus_9022_, v___x_9111_);
if (v___x_9112_ == 0)
{
uint32_t v___x_9113_; uint8_t v___x_9114_;
v___x_9113_ = 403;
v___x_9114_ = lean_uint32_dec_eq(v_httpStatus_9022_, v___x_9113_);
if (v___x_9114_ == 0)
{
goto v___jp_9097_;
}
else
{
uint8_t v___x_9115_; uint8_t v___x_9116_;
v___x_9115_ = 1;
v___x_9116_ = lean_uint8_dec_eq(v_hasAuthFailureHint_9024_, v___x_9115_);
if (v___x_9116_ == 0)
{
goto v___jp_9097_;
}
else
{
goto v___jp_9091_;
}
}
}
else
{
goto v___jp_9091_;
}
}
else
{
uint32_t v___x_9117_;
v___x_9117_ = 2;
v___y_9084_ = v___x_9117_;
goto v___jp_9083_;
}
}
else
{
uint8_t v___x_9118_; uint8_t v___x_9119_;
v___x_9118_ = 1;
v___x_9119_ = lean_uint8_dec_eq(v_hasQuotaBodyHint_9023_, v___x_9118_);
if (v___x_9119_ == 0)
{
uint32_t v___x_9120_;
v___x_9120_ = 1;
v___y_9084_ = v___x_9120_;
goto v___jp_9083_;
}
else
{
uint32_t v___x_9121_;
v___x_9121_ = 2;
v___y_9084_ = v___x_9121_;
goto v___jp_9083_;
}
}
v___jp_9027_:
{
uint32_t v___x_9031_; uint32_t v___x_9032_; uint32_t v_lo32_9033_; uint64_t v___x_9034_; uint64_t v___x_9035_; uint64_t v___x_9036_; uint64_t v___x_9037_; uint64_t v___x_9038_;
v___x_9031_ = 256;
v___x_9032_ = lean_uint32_lor(v___y_9029_, v___x_9031_);
v_lo32_9033_ = lean_uint32_lor(v___x_9032_, v___y_9030_);
v___x_9034_ = lean_uint32_to_uint64(v_lo32_9033_);
v___x_9035_ = lean_uint32_to_uint64(v___y_9028_);
v___x_9036_ = 32ULL;
v___x_9037_ = lean_uint64_shift_left(v___x_9035_, v___x_9036_);
v___x_9038_ = lean_uint64_lor(v___x_9034_, v___x_9037_);
return v___x_9038_;
}
v___jp_9039_:
{
uint32_t v___x_9042_;
v___x_9042_ = 512;
v___y_9028_ = v___y_9040_;
v___y_9029_ = v___y_9041_;
v___y_9030_ = v___x_9042_;
goto v___jp_9027_;
}
v___jp_9043_:
{
uint32_t v___x_9047_; uint8_t v___x_9048_;
v___x_9047_ = 1;
v___x_9048_ = lean_uint32_dec_eq(v___y_9045_, v___x_9047_);
if (v___x_9048_ == 0)
{
uint32_t v___x_9049_; uint8_t v___x_9050_;
v___x_9049_ = 4;
v___x_9050_ = lean_uint32_dec_eq(v___y_9045_, v___x_9049_);
if (v___x_9050_ == 0)
{
uint32_t v___x_9051_; uint8_t v___x_9052_;
v___x_9051_ = 5;
v___x_9052_ = lean_uint32_dec_eq(v___y_9045_, v___x_9051_);
if (v___x_9052_ == 0)
{
v___y_9028_ = v___y_9046_;
v___y_9029_ = v___y_9045_;
v___y_9030_ = v___y_9044_;
goto v___jp_9027_;
}
else
{
v___y_9040_ = v___y_9046_;
v___y_9041_ = v___y_9045_;
goto v___jp_9039_;
}
}
else
{
v___y_9040_ = v___y_9046_;
v___y_9041_ = v___y_9045_;
goto v___jp_9039_;
}
}
else
{
v___y_9040_ = v___y_9046_;
v___y_9041_ = v___y_9045_;
goto v___jp_9039_;
}
}
v___jp_9053_:
{
uint64_t v___x_9057_; uint8_t v___x_9058_;
v___x_9057_ = 4294967295ULL;
v___x_9058_ = lean_uint64_dec_le(v___y_9056_, v___x_9057_);
if (v___x_9058_ == 0)
{
uint32_t v___x_9059_;
v___x_9059_ = 4294967295;
v___y_9044_ = v___y_9055_;
v___y_9045_ = v___y_9054_;
v___y_9046_ = v___x_9059_;
goto v___jp_9043_;
}
else
{
uint32_t v___x_9060_;
v___x_9060_ = lean_uint64_to_uint32(v___y_9056_);
v___y_9044_ = v___y_9055_;
v___y_9045_ = v___y_9054_;
v___y_9046_ = v___x_9060_;
goto v___jp_9043_;
}
}
v___jp_9061_:
{
uint8_t v___x_9066_;
v___x_9066_ = lean_uint64_dec_le(v___y_9065_, v___y_9062_);
if (v___x_9066_ == 0)
{
v___y_9054_ = v___y_9064_;
v___y_9055_ = v___y_9063_;
v___y_9056_ = v___y_9062_;
goto v___jp_9053_;
}
else
{
v___y_9054_ = v___y_9064_;
v___y_9055_ = v___y_9063_;
v___y_9056_ = v___y_9065_;
goto v___jp_9053_;
}
}
v___jp_9067_:
{
uint8_t v___x_9073_;
v___x_9073_ = lean_uint64_dec_eq(v_retryAfterSecs_9025_, v___y_9068_);
if (v___x_9073_ == 0)
{
v___y_9062_ = v___y_9069_;
v___y_9063_ = v___y_9071_;
v___y_9064_ = v___y_9070_;
v___y_9065_ = v_retryAfterSecs_9025_;
goto v___jp_9061_;
}
else
{
v___y_9062_ = v___y_9069_;
v___y_9063_ = v___y_9071_;
v___y_9064_ = v___y_9070_;
v___y_9065_ = v___y_9072_;
goto v___jp_9061_;
}
}
v___jp_9074_:
{
uint32_t v___x_9079_; uint8_t v___x_9080_;
v___x_9079_ = 2;
v___x_9080_ = lean_uint32_dec_eq(v___y_9076_, v___x_9079_);
if (v___x_9080_ == 0)
{
uint64_t v___x_9081_;
v___x_9081_ = 15ULL;
v___y_9068_ = v___y_9075_;
v___y_9069_ = v___y_9078_;
v___y_9070_ = v___y_9076_;
v___y_9071_ = v___y_9077_;
v___y_9072_ = v___x_9081_;
goto v___jp_9067_;
}
else
{
uint64_t v___x_9082_;
v___x_9082_ = 300ULL;
v___y_9068_ = v___y_9075_;
v___y_9069_ = v___y_9078_;
v___y_9070_ = v___y_9076_;
v___y_9071_ = v___y_9077_;
v___y_9072_ = v___x_9082_;
goto v___jp_9067_;
}
}
v___jp_9083_:
{
uint32_t v___x_9085_; uint8_t v___x_9086_;
v___x_9085_ = 0;
v___x_9086_ = lean_uint32_dec_eq(v___y_9084_, v___x_9085_);
if (v___x_9086_ == 0)
{
uint64_t v___x_9087_; uint8_t v___x_9088_;
v___x_9087_ = 0ULL;
v___x_9088_ = lean_uint64_dec_eq(v_maxCooldownSecs_9026_, v___x_9087_);
if (v___x_9088_ == 0)
{
v___y_9075_ = v___x_9087_;
v___y_9076_ = v___y_9084_;
v___y_9077_ = v___x_9085_;
v___y_9078_ = v_maxCooldownSecs_9026_;
goto v___jp_9074_;
}
else
{
uint64_t v___x_9089_;
v___x_9089_ = 3600ULL;
v___y_9075_ = v___x_9087_;
v___y_9076_ = v___y_9084_;
v___y_9077_ = v___x_9085_;
v___y_9078_ = v___x_9089_;
goto v___jp_9074_;
}
}
else
{
uint64_t v___x_9090_;
v___x_9090_ = 0ULL;
return v___x_9090_;
}
}
v___jp_9091_:
{
uint32_t v___x_9092_;
v___x_9092_ = 3;
v___y_9084_ = v___x_9092_;
goto v___jp_9083_;
}
v___jp_9093_:
{
uint32_t v___x_9094_;
v___x_9094_ = 4;
v___y_9084_ = v___x_9094_;
goto v___jp_9083_;
}
v___jp_9095_:
{
uint32_t v___x_9096_;
v___x_9096_ = 0;
v___y_9084_ = v___x_9096_;
goto v___jp_9083_;
}
v___jp_9097_:
{
uint32_t v___x_9098_; uint8_t v___x_9099_;
v___x_9098_ = 529;
v___x_9099_ = lean_uint32_dec_eq(v_httpStatus_9022_, v___x_9098_);
if (v___x_9099_ == 0)
{
uint32_t v___x_9100_; uint8_t v___x_9101_;
v___x_9100_ = 503;
v___x_9101_ = lean_uint32_dec_eq(v_httpStatus_9022_, v___x_9100_);
if (v___x_9101_ == 0)
{
uint32_t v___x_9102_; uint8_t v___x_9103_;
v___x_9102_ = 500;
v___x_9103_ = lean_uint32_dec_le(v___x_9102_, v_httpStatus_9022_);
if (v___x_9103_ == 0)
{
goto v___jp_9095_;
}
else
{
uint32_t v___x_9104_; uint8_t v___x_9105_;
v___x_9104_ = 600;
v___x_9105_ = lean_uint32_dec_lt(v_httpStatus_9022_, v___x_9104_);
if (v___x_9105_ == 0)
{
goto v___jp_9095_;
}
else
{
uint32_t v___x_9106_;
v___x_9106_ = 5;
v___y_9084_ = v___x_9106_;
goto v___jp_9083_;
}
}
}
else
{
goto v___jp_9093_;
}
}
else
{
goto v___jp_9093_;
}
}
}
}

LEAN_EXPORT uint8_t orb_fleet_place_argmin_step(uint8_t v_aQueued_9134_, uint8_t v_aSpec_9135_, uint8_t v_aSoftDisk_9136_, uint8_t v_bQueued_9137_, uint8_t v_bSpec_9138_, uint8_t v_bSoftDisk_9139_, uint8_t v_idLexLt_9140_, uint32_t v_aLoad_9141_, uint32_t v_aCap_9142_, uint32_t v_aDiskGib_9143_, uint32_t v_bLoad_9144_, uint32_t v_bCap_9145_, uint32_t v_bDiskGib_9146_, uint64_t v_aMemAvail_9147_, uint64_t v_bMemAvail_9148_){
_start:
{
uint8_t v___x_9149_; uint8_t v___y_9151_; uint8_t v___y_9152_; uint8_t v___y_9165_; uint64_t v___y_9169_; uint64_t v___y_9170_; uint32_t v___y_9181_; uint64_t v___y_9182_; uint8_t v___y_9187_; uint8_t v___y_9188_; uint8_t v___y_9197_; uint8_t v___y_9201_; uint8_t v___y_9202_; uint8_t v___y_9209_; uint8_t v___x_9212_;
v___x_9149_ = 0;
v___x_9212_ = lean_uint8_dec_eq(v_aQueued_9134_, v___x_9149_);
if (v___x_9212_ == 0)
{
uint8_t v___x_9213_;
v___x_9213_ = 1;
v___y_9209_ = v___x_9213_;
goto v___jp_9208_;
}
else
{
v___y_9209_ = v___x_9149_;
goto v___jp_9208_;
}
v___jp_9150_:
{
uint8_t v___x_9153_;
v___x_9153_ = lean_uint8_dec_lt(v___y_9151_, v___y_9152_);
if (v___x_9153_ == 0)
{
uint8_t v___x_9154_;
v___x_9154_ = lean_uint8_dec_lt(v___y_9152_, v___y_9151_);
if (v___x_9154_ == 0)
{
uint8_t v___x_9155_;
v___x_9155_ = lean_uint64_dec_lt(v_bMemAvail_9148_, v_aMemAvail_9147_);
if (v___x_9155_ == 0)
{
uint8_t v___x_9156_;
v___x_9156_ = lean_uint64_dec_lt(v_aMemAvail_9147_, v_bMemAvail_9148_);
if (v___x_9156_ == 0)
{
uint8_t v___x_9157_;
v___x_9157_ = lean_uint32_dec_lt(v_bDiskGib_9146_, v_aDiskGib_9143_);
if (v___x_9157_ == 0)
{
uint8_t v___x_9158_;
v___x_9158_ = lean_uint32_dec_lt(v_aDiskGib_9143_, v_bDiskGib_9146_);
if (v___x_9158_ == 0)
{
uint8_t v___x_9159_; uint8_t v___x_9160_;
v___x_9159_ = 1;
v___x_9160_ = lean_uint8_dec_eq(v_idLexLt_9140_, v___x_9159_);
if (v___x_9160_ == 0)
{
return v___x_9149_;
}
else
{
return v___x_9159_;
}
}
else
{
return v___x_9149_;
}
}
else
{
uint8_t v___x_9161_;
v___x_9161_ = 1;
return v___x_9161_;
}
}
else
{
return v___x_9149_;
}
}
else
{
uint8_t v___x_9162_;
v___x_9162_ = 1;
return v___x_9162_;
}
}
else
{
return v___x_9149_;
}
}
else
{
uint8_t v___x_9163_;
v___x_9163_ = 1;
return v___x_9163_;
}
}
v___jp_9164_:
{
uint8_t v___x_9166_;
v___x_9166_ = lean_uint8_dec_eq(v_bSoftDisk_9139_, v___x_9149_);
if (v___x_9166_ == 0)
{
uint8_t v___x_9167_;
v___x_9167_ = 1;
v___y_9151_ = v___y_9165_;
v___y_9152_ = v___x_9167_;
goto v___jp_9150_;
}
else
{
v___y_9151_ = v___y_9165_;
v___y_9152_ = v___x_9149_;
goto v___jp_9150_;
}
}
v___jp_9168_:
{
uint64_t v___x_9171_; uint64_t v_lhs_9172_; uint64_t v___x_9173_; uint64_t v_rhs_9174_; uint8_t v___x_9175_;
v___x_9171_ = lean_uint32_to_uint64(v_aLoad_9141_);
v_lhs_9172_ = lean_uint64_mul(v___x_9171_, v___y_9170_);
v___x_9173_ = lean_uint32_to_uint64(v_bLoad_9144_);
v_rhs_9174_ = lean_uint64_mul(v___x_9173_, v___y_9169_);
v___x_9175_ = lean_uint64_dec_lt(v_lhs_9172_, v_rhs_9174_);
if (v___x_9175_ == 0)
{
uint8_t v___x_9176_;
v___x_9176_ = lean_uint64_dec_lt(v_rhs_9174_, v_lhs_9172_);
if (v___x_9176_ == 0)
{
uint8_t v___x_9177_;
v___x_9177_ = lean_uint8_dec_eq(v_aSoftDisk_9136_, v___x_9149_);
if (v___x_9177_ == 0)
{
uint8_t v___x_9178_;
v___x_9178_ = 1;
v___y_9165_ = v___x_9178_;
goto v___jp_9164_;
}
else
{
v___y_9165_ = v___x_9149_;
goto v___jp_9164_;
}
}
else
{
return v___x_9149_;
}
}
else
{
uint8_t v___x_9179_;
v___x_9179_ = 1;
return v___x_9179_;
}
}
v___jp_9180_:
{
uint8_t v___x_9183_;
v___x_9183_ = lean_uint32_dec_eq(v_bCap_9145_, v___y_9181_);
if (v___x_9183_ == 0)
{
uint64_t v___x_9184_;
v___x_9184_ = lean_uint32_to_uint64(v_bCap_9145_);
v___y_9169_ = v___y_9182_;
v___y_9170_ = v___x_9184_;
goto v___jp_9168_;
}
else
{
uint64_t v___x_9185_;
v___x_9185_ = 1ULL;
v___y_9169_ = v___y_9182_;
v___y_9170_ = v___x_9185_;
goto v___jp_9168_;
}
}
v___jp_9186_:
{
uint8_t v___x_9189_;
v___x_9189_ = lean_uint8_dec_lt(v___y_9187_, v___y_9188_);
if (v___x_9189_ == 0)
{
uint8_t v___x_9190_;
v___x_9190_ = lean_uint8_dec_lt(v___y_9188_, v___y_9187_);
if (v___x_9190_ == 0)
{
uint32_t v___x_9191_; uint8_t v___x_9192_;
v___x_9191_ = 0;
v___x_9192_ = lean_uint32_dec_eq(v_aCap_9142_, v___x_9191_);
if (v___x_9192_ == 0)
{
uint64_t v___x_9193_;
v___x_9193_ = lean_uint32_to_uint64(v_aCap_9142_);
v___y_9181_ = v___x_9191_;
v___y_9182_ = v___x_9193_;
goto v___jp_9180_;
}
else
{
uint64_t v___x_9194_;
v___x_9194_ = 1ULL;
v___y_9181_ = v___x_9191_;
v___y_9182_ = v___x_9194_;
goto v___jp_9180_;
}
}
else
{
return v___x_9149_;
}
}
else
{
uint8_t v___x_9195_;
v___x_9195_ = 1;
return v___x_9195_;
}
}
v___jp_9196_:
{
uint8_t v___x_9198_;
v___x_9198_ = lean_uint8_dec_eq(v_bSpec_9138_, v___x_9149_);
if (v___x_9198_ == 0)
{
uint8_t v___x_9199_;
v___x_9199_ = 1;
v___y_9187_ = v___y_9197_;
v___y_9188_ = v___x_9199_;
goto v___jp_9186_;
}
else
{
v___y_9187_ = v___y_9197_;
v___y_9188_ = v___x_9149_;
goto v___jp_9186_;
}
}
v___jp_9200_:
{
uint8_t v___x_9203_;
v___x_9203_ = lean_uint8_dec_lt(v___y_9201_, v___y_9202_);
if (v___x_9203_ == 0)
{
uint8_t v___x_9204_;
v___x_9204_ = lean_uint8_dec_lt(v___y_9202_, v___y_9201_);
if (v___x_9204_ == 0)
{
uint8_t v___x_9205_;
v___x_9205_ = lean_uint8_dec_eq(v_aSpec_9135_, v___x_9149_);
if (v___x_9205_ == 0)
{
uint8_t v___x_9206_;
v___x_9206_ = 1;
v___y_9197_ = v___x_9206_;
goto v___jp_9196_;
}
else
{
v___y_9197_ = v___x_9149_;
goto v___jp_9196_;
}
}
else
{
return v___x_9149_;
}
}
else
{
uint8_t v___x_9207_;
v___x_9207_ = 1;
return v___x_9207_;
}
}
v___jp_9208_:
{
uint8_t v___x_9210_;
v___x_9210_ = lean_uint8_dec_eq(v_bQueued_9137_, v___x_9149_);
if (v___x_9210_ == 0)
{
uint8_t v___x_9211_;
v___x_9211_ = 1;
v___y_9201_ = v___y_9209_;
v___y_9202_ = v___x_9211_;
goto v___jp_9200_;
}
else
{
v___y_9201_ = v___y_9209_;
v___y_9202_ = v___x_9149_;
goto v___jp_9200_;
}
}
}
}

LEAN_EXPORT uint64_t orb_pool_pacer_step(uint8_t v_mode_9246_, uint64_t v_prevDebtTokenMs_9247_, uint64_t v_elapsedMs_9248_, uint64_t v_rateTokensPerMin_9249_, uint64_t v_addedTokens_9250_, uint64_t v_maxDelayMs_9251_){
_start:
{
uint64_t v___x_9252_; uint64_t v___y_9254_; uint64_t v___y_9255_; uint64_t v___y_9265_; uint64_t v___y_9266_; uint64_t v___y_9267_; uint64_t v___y_9268_; uint64_t v___y_9275_; uint64_t v___y_9276_; uint64_t v___y_9277_; uint64_t v___y_9281_; uint64_t v___y_9282_; uint64_t v___y_9283_; uint64_t v___y_9284_; uint64_t v___y_9289_; uint64_t v___y_9290_; uint64_t v___y_9291_; uint64_t v___y_9292_; uint64_t v___y_9295_; uint8_t v___x_9299_;
v___x_9252_ = 0ULL;
v___x_9299_ = lean_uint64_dec_eq(v_rateTokensPerMin_9249_, v___x_9252_);
if (v___x_9299_ == 0)
{
uint64_t v___x_9300_; uint8_t v___x_9301_;
v___x_9300_ = 100000000000ULL;
v___x_9301_ = lean_uint64_dec_le(v_rateTokensPerMin_9249_, v___x_9300_);
if (v___x_9301_ == 0)
{
v___y_9295_ = v___x_9300_;
goto v___jp_9294_;
}
else
{
v___y_9295_ = v_rateTokensPerMin_9249_;
goto v___jp_9294_;
}
}
else
{
return v___x_9252_;
}
v___jp_9253_:
{
uint8_t v___x_9256_; uint8_t v___x_9257_;
v___x_9256_ = 0;
v___x_9257_ = lean_uint8_dec_eq(v_mode_9246_, v___x_9256_);
if (v___x_9257_ == 0)
{
uint8_t v___x_9258_;
v___x_9258_ = lean_uint64_dec_eq(v___y_9255_, v___x_9252_);
if (v___x_9258_ == 0)
{
uint64_t v___x_9259_; uint64_t v___x_9260_; uint64_t v___x_9261_; uint64_t v_rawDelayMs_9262_; uint8_t v___x_9263_;
v___x_9259_ = 1ULL;
v___x_9260_ = lean_uint64_sub(v___y_9254_, v___x_9259_);
v___x_9261_ = lean_uint64_add(v___y_9255_, v___x_9260_);
v_rawDelayMs_9262_ = lean_uint64_div(v___x_9261_, v___y_9254_);
v___x_9263_ = lean_uint64_dec_le(v_rawDelayMs_9262_, v_maxDelayMs_9251_);
if (v___x_9263_ == 0)
{
return v_maxDelayMs_9251_;
}
else
{
return v_rawDelayMs_9262_;
}
}
else
{
return v___x_9252_;
}
}
else
{
return v___y_9255_;
}
}
v___jp_9264_:
{
uint64_t v___x_9269_; uint64_t v_addUnits_9270_; uint64_t v_room_9271_; uint8_t v___x_9272_;
v___x_9269_ = 60000ULL;
v_addUnits_9270_ = lean_uint64_mul(v___y_9268_, v___x_9269_);
v_room_9271_ = lean_uint64_sub(v___y_9267_, v___y_9266_);
v___x_9272_ = lean_uint64_dec_le(v_addUnits_9270_, v_room_9271_);
if (v___x_9272_ == 0)
{
v___y_9254_ = v___y_9265_;
v___y_9255_ = v___y_9267_;
goto v___jp_9253_;
}
else
{
uint64_t v___x_9273_;
v___x_9273_ = lean_uint64_add(v___y_9266_, v_addUnits_9270_);
v___y_9254_ = v___y_9265_;
v___y_9255_ = v___x_9273_;
goto v___jp_9253_;
}
}
v___jp_9274_:
{
uint64_t v___x_9278_; uint8_t v___x_9279_;
v___x_9278_ = 200000000000ULL;
v___x_9279_ = lean_uint64_dec_le(v_addedTokens_9250_, v___x_9278_);
if (v___x_9279_ == 0)
{
v___y_9265_ = v___y_9275_;
v___y_9266_ = v___y_9277_;
v___y_9267_ = v___y_9276_;
v___y_9268_ = v___x_9278_;
goto v___jp_9264_;
}
else
{
v___y_9265_ = v___y_9275_;
v___y_9266_ = v___y_9277_;
v___y_9267_ = v___y_9276_;
v___y_9268_ = v_addedTokens_9250_;
goto v___jp_9264_;
}
}
v___jp_9280_:
{
uint64_t v_drained_9285_; uint8_t v___x_9286_;
v_drained_9285_ = lean_uint64_mul(v___y_9284_, v___y_9282_);
v___x_9286_ = lean_uint64_dec_le(v_drained_9285_, v___y_9281_);
if (v___x_9286_ == 0)
{
v___y_9275_ = v___y_9282_;
v___y_9276_ = v___y_9283_;
v___y_9277_ = v___x_9252_;
goto v___jp_9274_;
}
else
{
uint64_t v___x_9287_;
v___x_9287_ = lean_uint64_sub(v___y_9281_, v_drained_9285_);
v___y_9275_ = v___y_9282_;
v___y_9276_ = v___y_9283_;
v___y_9277_ = v___x_9287_;
goto v___jp_9274_;
}
}
v___jp_9288_:
{
uint8_t v___x_9293_;
v___x_9293_ = lean_uint64_dec_le(v_elapsedMs_9248_, v___y_9290_);
if (v___x_9293_ == 0)
{
v___y_9281_ = v___y_9292_;
v___y_9282_ = v___y_9289_;
v___y_9283_ = v___y_9291_;
v___y_9284_ = v___y_9290_;
goto v___jp_9280_;
}
else
{
v___y_9281_ = v___y_9292_;
v___y_9282_ = v___y_9289_;
v___y_9283_ = v___y_9291_;
v___y_9284_ = v_elapsedMs_9248_;
goto v___jp_9280_;
}
}
v___jp_9294_:
{
uint64_t v___x_9296_; uint64_t v_maxDebt_9297_; uint8_t v___x_9298_;
v___x_9296_ = 120000ULL;
v_maxDebt_9297_ = lean_uint64_mul(v___y_9295_, v___x_9296_);
v___x_9298_ = lean_uint64_dec_le(v_prevDebtTokenMs_9247_, v_maxDebt_9297_);
if (v___x_9298_ == 0)
{
v___y_9289_ = v___y_9295_;
v___y_9290_ = v___x_9296_;
v___y_9291_ = v_maxDebt_9297_;
v___y_9292_ = v_maxDebt_9297_;
goto v___jp_9288_;
}
else
{
v___y_9289_ = v___y_9295_;
v___y_9290_ = v___x_9296_;
v___y_9291_ = v_maxDebt_9297_;
v___y_9292_ = v_prevDebtTokenMs_9247_;
goto v___jp_9288_;
}
}
}
}

LEAN_EXPORT uint32_t orb_confinement_scan_step(uint8_t v_hasNullByte_9316_, uint8_t v_hasDotDotSegment_9317_, uint8_t v_escapesRoot_9318_, uint8_t v_hasUnsafeEnvKey_9319_, uint8_t v_touchesSensitivePath_9320_, uint8_t v_isSymlinkEscape_9321_, uint32_t v_pathLen_9322_, uint32_t v_maxPathLen_9323_){
_start:
{
uint32_t v___x_9324_; uint8_t v___x_9325_;
v___x_9324_ = 0;
v___x_9325_ = lean_uint32_dec_eq(v_maxPathLen_9323_, v___x_9324_);
if (v___x_9325_ == 0)
{
uint8_t v___x_9326_;
v___x_9326_ = lean_uint32_dec_eq(v_pathLen_9322_, v___x_9324_);
if (v___x_9326_ == 0)
{
uint8_t v___x_9327_;
v___x_9327_ = lean_uint32_dec_lt(v_maxPathLen_9323_, v_pathLen_9322_);
if (v___x_9327_ == 0)
{
uint8_t v___x_9328_; uint8_t v___x_9329_;
v___x_9328_ = 0;
v___x_9329_ = lean_uint8_dec_eq(v_hasNullByte_9316_, v___x_9328_);
if (v___x_9329_ == 0)
{
uint32_t v___x_9330_;
v___x_9330_ = 2;
return v___x_9330_;
}
else
{
uint8_t v___x_9331_;
v___x_9331_ = lean_uint8_dec_eq(v_hasDotDotSegment_9317_, v___x_9328_);
if (v___x_9331_ == 0)
{
uint32_t v___x_9332_;
v___x_9332_ = 3;
return v___x_9332_;
}
else
{
uint8_t v___x_9333_;
v___x_9333_ = lean_uint8_dec_eq(v_escapesRoot_9318_, v___x_9328_);
if (v___x_9333_ == 0)
{
uint32_t v___x_9334_;
v___x_9334_ = 4;
return v___x_9334_;
}
else
{
uint8_t v___x_9335_;
v___x_9335_ = lean_uint8_dec_eq(v_isSymlinkEscape_9321_, v___x_9328_);
if (v___x_9335_ == 0)
{
uint32_t v___x_9336_;
v___x_9336_ = 5;
return v___x_9336_;
}
else
{
uint8_t v___x_9337_;
v___x_9337_ = lean_uint8_dec_eq(v_hasUnsafeEnvKey_9319_, v___x_9328_);
if (v___x_9337_ == 0)
{
uint32_t v___x_9338_;
v___x_9338_ = 6;
return v___x_9338_;
}
else
{
uint8_t v___x_9339_;
v___x_9339_ = lean_uint8_dec_eq(v_touchesSensitivePath_9320_, v___x_9328_);
if (v___x_9339_ == 0)
{
uint32_t v___x_9340_;
v___x_9340_ = 7;
return v___x_9340_;
}
else
{
uint32_t v___x_9341_;
v___x_9341_ = 256;
return v___x_9341_;
}
}
}
}
}
}
}
else
{
uint32_t v___x_9342_;
v___x_9342_ = 1;
return v___x_9342_;
}
}
else
{
uint32_t v___x_9343_;
v___x_9343_ = 1;
return v___x_9343_;
}
}
else
{
uint32_t v___x_9344_;
v___x_9344_ = 1;
return v___x_9344_;
}
}
}

LEAN_EXPORT uint32_t orb_job_identity_eq256_step(uint64_t v_a0_9363_, uint64_t v_a1_9364_, uint64_t v_a2_9365_, uint64_t v_a3_9366_, uint64_t v_b0_9367_, uint64_t v_b1_9368_, uint64_t v_b2_9369_, uint64_t v_b3_9370_, uint8_t v_hasActiveMatch_9371_, uint8_t v_hasTerminalReceipt_9372_){
_start:
{
uint64_t v___x_9373_; uint64_t v___x_9374_; uint64_t v___x_9375_; uint64_t v___x_9376_; uint8_t v___x_9377_;
v___x_9373_ = lean_uint64_lor(v_a0_9363_, v_a1_9364_);
v___x_9374_ = lean_uint64_lor(v___x_9373_, v_a2_9365_);
v___x_9375_ = lean_uint64_lor(v___x_9374_, v_a3_9366_);
v___x_9376_ = 0ULL;
v___x_9377_ = lean_uint64_dec_eq(v___x_9375_, v___x_9376_);
if (v___x_9377_ == 0)
{
uint64_t v___x_9378_; uint64_t v___x_9379_; uint64_t v___x_9380_; uint64_t v___x_9381_; uint64_t v___x_9382_; uint64_t v___x_9383_; uint64_t v_diff_9384_; uint8_t v___x_9385_;
v___x_9378_ = lean_uint64_xor(v_a0_9363_, v_b0_9367_);
v___x_9379_ = lean_uint64_xor(v_a1_9364_, v_b1_9368_);
v___x_9380_ = lean_uint64_lor(v___x_9378_, v___x_9379_);
v___x_9381_ = lean_uint64_xor(v_a2_9365_, v_b2_9369_);
v___x_9382_ = lean_uint64_lor(v___x_9380_, v___x_9381_);
v___x_9383_ = lean_uint64_xor(v_a3_9366_, v_b3_9370_);
v_diff_9384_ = lean_uint64_lor(v___x_9382_, v___x_9383_);
v___x_9385_ = lean_uint64_dec_eq(v_diff_9384_, v___x_9376_);
if (v___x_9385_ == 0)
{
goto v___jp_9386_;
}
else
{
uint8_t v___x_9392_; uint8_t v___x_9393_;
v___x_9392_ = 1;
v___x_9393_ = lean_uint8_dec_eq(v_hasTerminalReceipt_9372_, v___x_9392_);
if (v___x_9393_ == 0)
{
goto v___jp_9386_;
}
else
{
uint32_t v___x_9394_;
v___x_9394_ = 2;
return v___x_9394_;
}
}
v___jp_9386_:
{
if (v___x_9385_ == 0)
{
uint32_t v___x_9387_;
v___x_9387_ = 256;
return v___x_9387_;
}
else
{
uint8_t v___x_9388_; uint8_t v___x_9389_;
v___x_9388_ = 1;
v___x_9389_ = lean_uint8_dec_eq(v_hasActiveMatch_9371_, v___x_9388_);
if (v___x_9389_ == 0)
{
uint32_t v___x_9390_;
v___x_9390_ = 256;
return v___x_9390_;
}
else
{
uint32_t v___x_9391_;
v___x_9391_ = 1;
return v___x_9391_;
}
}
}
}
else
{
uint32_t v___x_9395_;
v___x_9395_ = 3;
return v___x_9395_;
}
}
}

LEAN_EXPORT uint32_t orb_validation_dag_step(uint32_t v_totalDeps_9418_, uint32_t v_passedDeps_9419_, uint32_t v_failedDeps_9420_, uint8_t v_alreadyClaimed_9421_, uint8_t v_alreadyPassed_9422_, uint8_t v_candidateExactMatch_9423_){
_start:
{
uint64_t v___x_9424_; uint64_t v___x_9425_; uint64_t v___x_9426_; uint64_t v___x_9427_; uint8_t v___x_9428_;
v___x_9424_ = lean_uint32_to_uint64(v_totalDeps_9418_);
v___x_9425_ = lean_uint32_to_uint64(v_passedDeps_9419_);
v___x_9426_ = lean_uint32_to_uint64(v_failedDeps_9420_);
v___x_9427_ = lean_uint64_add(v___x_9425_, v___x_9426_);
v___x_9428_ = lean_uint64_dec_lt(v___x_9424_, v___x_9427_);
if (v___x_9428_ == 0)
{
uint8_t v___x_9429_; uint8_t v___x_9430_;
v___x_9429_ = 1;
v___x_9430_ = lean_uint8_dec_eq(v_candidateExactMatch_9423_, v___x_9429_);
if (v___x_9430_ == 0)
{
uint32_t v___x_9431_;
v___x_9431_ = 4;
return v___x_9431_;
}
else
{
uint8_t v___x_9432_; uint8_t v___x_9433_;
v___x_9432_ = 0;
v___x_9433_ = lean_uint8_dec_eq(v_alreadyPassed_9422_, v___x_9432_);
if (v___x_9433_ == 0)
{
uint32_t v___x_9434_;
v___x_9434_ = 3;
return v___x_9434_;
}
else
{
uint32_t v___x_9435_; uint8_t v___x_9436_;
v___x_9435_ = 0;
v___x_9436_ = lean_uint32_dec_lt(v___x_9435_, v_failedDeps_9420_);
if (v___x_9436_ == 0)
{
uint8_t v___x_9437_;
v___x_9437_ = lean_uint8_dec_eq(v_alreadyClaimed_9421_, v___x_9432_);
if (v___x_9437_ == 0)
{
uint32_t v___x_9438_;
v___x_9438_ = 1;
return v___x_9438_;
}
else
{
uint8_t v___x_9439_;
v___x_9439_ = lean_uint32_dec_lt(v_passedDeps_9419_, v_totalDeps_9418_);
if (v___x_9439_ == 0)
{
uint32_t v___x_9440_;
v___x_9440_ = 257;
return v___x_9440_;
}
else
{
uint32_t v___x_9441_;
v___x_9441_ = 1;
return v___x_9441_;
}
}
}
else
{
uint32_t v___x_9442_;
v___x_9442_ = 2;
return v___x_9442_;
}
}
}
}
else
{
uint32_t v___x_9443_;
v___x_9443_ = 0;
return v___x_9443_;
}
}
}

LEAN_EXPORT uint64_t orb_fts5_lexer_step(uint32_t v_state_9458_, uint32_t v_charClass_9459_, uint32_t v_tokenLen_9460_, uint32_t v_maxTokens_9461_, uint32_t v_emittedTokens_9462_){
_start:
{
uint32_t v___y_9464_; uint32_t v___y_9465_; uint32_t v___y_9488_; uint32_t v___y_9489_; uint32_t v___y_9490_; uint32_t v___x_9499_; uint8_t v___x_9500_;
v___x_9499_ = 0;
v___x_9500_ = lean_uint32_dec_eq(v_maxTokens_9461_, v___x_9499_);
if (v___x_9500_ == 0)
{
uint8_t v___x_9501_;
v___x_9501_ = lean_uint32_dec_le(v_maxTokens_9461_, v_emittedTokens_9462_);
if (v___x_9501_ == 0)
{
uint32_t v___x_9502_; uint32_t v___y_9504_; uint32_t v___y_9505_; uint8_t v___x_9509_;
v___x_9502_ = 2;
v___x_9509_ = lean_uint32_dec_lt(v___x_9502_, v_state_9458_);
if (v___x_9509_ == 0)
{
uint32_t v___x_9510_; uint8_t v___x_9511_;
v___x_9510_ = 3;
v___x_9511_ = lean_uint32_dec_lt(v___x_9510_, v_charClass_9459_);
if (v___x_9511_ == 0)
{
uint8_t v___x_9512_;
v___x_9512_ = lean_uint32_dec_eq(v_state_9458_, v___x_9499_);
if (v___x_9512_ == 0)
{
uint32_t v___x_9513_; uint8_t v___x_9518_;
v___x_9513_ = 1;
v___x_9518_ = lean_uint32_dec_eq(v_state_9458_, v___x_9513_);
if (v___x_9518_ == 0)
{
uint8_t v___x_9519_;
v___x_9519_ = lean_uint32_dec_eq(v_charClass_9459_, v___x_9502_);
if (v___x_9519_ == 0)
{
uint8_t v___x_9520_;
v___x_9520_ = lean_uint32_dec_eq(v_charClass_9459_, v___x_9513_);
if (v___x_9520_ == 0)
{
uint8_t v___x_9521_;
v___x_9521_ = lean_uint32_dec_lt(v___x_9499_, v_tokenLen_9460_);
if (v___x_9521_ == 0)
{
goto v___jp_9471_;
}
else
{
uint8_t v___x_9522_;
v___x_9522_ = lean_uint32_dec_eq(v_charClass_9459_, v___x_9499_);
if (v___x_9522_ == 0)
{
goto v___jp_9471_;
}
else
{
goto v___jp_9477_;
}
}
}
else
{
goto v___jp_9477_;
}
}
else
{
uint8_t v___x_9523_; uint32_t v___y_9525_;
v___x_9523_ = lean_uint32_dec_lt(v___x_9499_, v_tokenLen_9460_);
if (v___x_9523_ == 0)
{
v___y_9525_ = v_emittedTokens_9462_;
goto v___jp_9524_;
}
else
{
uint32_t v___x_9528_;
v___x_9528_ = lean_uint32_add(v_emittedTokens_9462_, v___x_9513_);
v___y_9525_ = v___x_9528_;
goto v___jp_9524_;
}
v___jp_9524_:
{
if (v___x_9523_ == 0)
{
uint32_t v___x_9526_;
v___x_9526_ = 256;
v___y_9464_ = v___y_9525_;
v___y_9465_ = v___x_9526_;
goto v___jp_9463_;
}
else
{
uint32_t v___x_9527_;
v___x_9527_ = 261;
v___y_9464_ = v___y_9525_;
v___y_9465_ = v___x_9527_;
goto v___jp_9463_;
}
}
}
}
else
{
uint8_t v___x_9529_;
v___x_9529_ = lean_uint32_dec_eq(v_charClass_9459_, v___x_9513_);
if (v___x_9529_ == 0)
{
uint8_t v___x_9530_;
v___x_9530_ = lean_uint32_dec_eq(v_charClass_9459_, v___x_9510_);
if (v___x_9530_ == 0)
{
goto v___jp_9514_;
}
else
{
uint8_t v___x_9531_;
v___x_9531_ = lean_uint32_dec_le(v___x_9502_, v_tokenLen_9460_);
if (v___x_9531_ == 0)
{
goto v___jp_9514_;
}
else
{
uint32_t v_nextEmit_9532_; uint64_t v___x_9533_; uint64_t v___x_9534_; uint64_t v___x_9535_; uint64_t v___x_9536_; uint64_t v___x_9537_;
v_nextEmit_9532_ = lean_uint32_add(v_emittedTokens_9462_, v___x_9513_);
v___x_9533_ = 259ULL;
v___x_9534_ = lean_uint32_to_uint64(v_nextEmit_9532_);
v___x_9535_ = 32ULL;
v___x_9536_ = lean_uint64_shift_left(v___x_9534_, v___x_9535_);
v___x_9537_ = lean_uint64_lor(v___x_9533_, v___x_9536_);
return v___x_9537_;
}
}
}
else
{
uint64_t v___x_9538_; uint64_t v___x_9539_; uint64_t v___x_9540_; uint64_t v___x_9541_; uint64_t v___x_9542_;
v___x_9538_ = 65793ULL;
v___x_9539_ = lean_uint32_to_uint64(v_emittedTokens_9462_);
v___x_9540_ = 32ULL;
v___x_9541_ = lean_uint64_shift_left(v___x_9539_, v___x_9540_);
v___x_9542_ = lean_uint64_lor(v___x_9538_, v___x_9541_);
return v___x_9542_;
}
}
v___jp_9514_:
{
uint32_t v_nextEmit_9515_; uint8_t v___x_9516_;
v_nextEmit_9515_ = lean_uint32_add(v_emittedTokens_9462_, v___x_9513_);
v___x_9516_ = lean_uint32_dec_eq(v_charClass_9459_, v___x_9502_);
if (v___x_9516_ == 0)
{
v___y_9504_ = v_nextEmit_9515_;
v___y_9505_ = v___x_9499_;
goto v___jp_9503_;
}
else
{
uint8_t v___x_9517_;
v___x_9517_ = lean_uint32_dec_lt(v_nextEmit_9515_, v_maxTokens_9461_);
if (v___x_9517_ == 0)
{
v___y_9504_ = v_nextEmit_9515_;
v___y_9505_ = v___x_9499_;
goto v___jp_9503_;
}
else
{
v___y_9504_ = v_nextEmit_9515_;
v___y_9505_ = v___x_9502_;
goto v___jp_9503_;
}
}
}
}
else
{
uint32_t v___x_9543_; uint8_t v___x_9544_;
v___x_9543_ = 1;
v___x_9544_ = lean_uint32_dec_eq(v_charClass_9459_, v___x_9543_);
if (v___x_9544_ == 0)
{
uint8_t v___x_9545_;
v___x_9545_ = lean_uint32_dec_eq(v_charClass_9459_, v___x_9502_);
if (v___x_9545_ == 0)
{
uint64_t v___x_9546_; uint64_t v___x_9547_; uint64_t v___x_9548_; uint64_t v___x_9549_; uint64_t v___x_9550_;
v___x_9546_ = 256ULL;
v___x_9547_ = lean_uint32_to_uint64(v_emittedTokens_9462_);
v___x_9548_ = 32ULL;
v___x_9549_ = lean_uint64_shift_left(v___x_9547_, v___x_9548_);
v___x_9550_ = lean_uint64_lor(v___x_9546_, v___x_9549_);
return v___x_9550_;
}
else
{
uint64_t v___x_9551_; uint64_t v___x_9552_; uint64_t v___x_9553_; uint64_t v___x_9554_; uint64_t v___x_9555_;
v___x_9551_ = 131332ULL;
v___x_9552_ = lean_uint32_to_uint64(v_emittedTokens_9462_);
v___x_9553_ = 32ULL;
v___x_9554_ = lean_uint64_shift_left(v___x_9552_, v___x_9553_);
v___x_9555_ = lean_uint64_lor(v___x_9551_, v___x_9554_);
return v___x_9555_;
}
}
else
{
uint64_t v___x_9556_; uint64_t v___x_9557_; uint64_t v___x_9558_; uint64_t v___x_9559_; uint64_t v___x_9560_;
v___x_9556_ = 65793ULL;
v___x_9557_ = lean_uint32_to_uint64(v_emittedTokens_9462_);
v___x_9558_ = 32ULL;
v___x_9559_ = lean_uint64_shift_left(v___x_9557_, v___x_9558_);
v___x_9560_ = lean_uint64_lor(v___x_9556_, v___x_9559_);
return v___x_9560_;
}
}
}
else
{
goto v___jp_9483_;
}
}
else
{
goto v___jp_9483_;
}
v___jp_9503_:
{
uint8_t v___x_9506_;
v___x_9506_ = lean_uint32_dec_eq(v___y_9505_, v___x_9502_);
if (v___x_9506_ == 0)
{
uint32_t v___x_9507_;
v___x_9507_ = 258;
v___y_9488_ = v___y_9504_;
v___y_9489_ = v___y_9505_;
v___y_9490_ = v___x_9507_;
goto v___jp_9487_;
}
else
{
uint32_t v___x_9508_;
v___x_9508_ = 262;
v___y_9488_ = v___y_9504_;
v___y_9489_ = v___y_9505_;
v___y_9490_ = v___x_9508_;
goto v___jp_9487_;
}
}
}
else
{
goto v___jp_9483_;
}
}
else
{
goto v___jp_9483_;
}
v___jp_9463_:
{
uint64_t v___x_9466_; uint64_t v___x_9467_; uint64_t v___x_9468_; uint64_t v___x_9469_; uint64_t v___x_9470_;
v___x_9466_ = lean_uint32_to_uint64(v___y_9465_);
v___x_9467_ = lean_uint32_to_uint64(v___y_9464_);
v___x_9468_ = 32ULL;
v___x_9469_ = lean_uint64_shift_left(v___x_9467_, v___x_9468_);
v___x_9470_ = lean_uint64_lor(v___x_9466_, v___x_9469_);
return v___x_9470_;
}
v___jp_9471_:
{
uint64_t v___x_9472_; uint64_t v___x_9473_; uint64_t v___x_9474_; uint64_t v___x_9475_; uint64_t v___x_9476_;
v___x_9472_ = 131328ULL;
v___x_9473_ = lean_uint32_to_uint64(v_emittedTokens_9462_);
v___x_9474_ = 32ULL;
v___x_9475_ = lean_uint64_shift_left(v___x_9473_, v___x_9474_);
v___x_9476_ = lean_uint64_lor(v___x_9472_, v___x_9475_);
return v___x_9476_;
}
v___jp_9477_:
{
uint64_t v___x_9478_; uint64_t v___x_9479_; uint64_t v___x_9480_; uint64_t v___x_9481_; uint64_t v___x_9482_;
v___x_9478_ = 131329ULL;
v___x_9479_ = lean_uint32_to_uint64(v_emittedTokens_9462_);
v___x_9480_ = 32ULL;
v___x_9481_ = lean_uint64_shift_left(v___x_9479_, v___x_9480_);
v___x_9482_ = lean_uint64_lor(v___x_9478_, v___x_9481_);
return v___x_9482_;
}
v___jp_9483_:
{
uint64_t v___x_9484_; uint64_t v___x_9485_; uint64_t v___x_9486_;
v___x_9484_ = lean_uint32_to_uint64(v_emittedTokens_9462_);
v___x_9485_ = 32ULL;
v___x_9486_ = lean_uint64_shift_left(v___x_9484_, v___x_9485_);
return v___x_9486_;
}
v___jp_9487_:
{
uint32_t v___x_9491_; uint32_t v___x_9492_; uint32_t v___x_9493_; uint64_t v___x_9494_; uint64_t v___x_9495_; uint64_t v___x_9496_; uint64_t v___x_9497_; uint64_t v___x_9498_;
v___x_9491_ = 16;
v___x_9492_ = lean_uint32_shift_left(v___y_9489_, v___x_9491_);
v___x_9493_ = lean_uint32_lor(v___y_9490_, v___x_9492_);
v___x_9494_ = lean_uint32_to_uint64(v___x_9493_);
v___x_9495_ = lean_uint32_to_uint64(v___y_9488_);
v___x_9496_ = 32ULL;
v___x_9497_ = lean_uint64_shift_left(v___x_9495_, v___x_9496_);
v___x_9498_ = lean_uint64_lor(v___x_9494_, v___x_9497_);
return v___x_9498_;
}
}
}

LEAN_EXPORT uint64_t orb_utf8_utf16_window_step(uint32_t v_byteIdx_9573_, uint32_t v_byteLen_9574_, uint32_t v_leadByte_9575_, uint32_t v_utf16Units_9576_, uint32_t v_maxUtf16Units_9577_){
_start:
{
uint32_t v___y_9583_; uint32_t v___y_9584_; uint32_t v___y_9609_; uint32_t v___x_9628_; uint8_t v___x_9629_;
v___x_9628_ = 127;
v___x_9629_ = lean_uint32_dec_le(v_leadByte_9575_, v___x_9628_);
if (v___x_9629_ == 0)
{
uint32_t v___x_9630_; uint8_t v___x_9631_;
v___x_9630_ = 194;
v___x_9631_ = lean_uint32_dec_le(v___x_9630_, v_leadByte_9575_);
if (v___x_9631_ == 0)
{
goto v___jp_9622_;
}
else
{
uint32_t v___x_9632_; uint8_t v___x_9633_;
v___x_9632_ = 223;
v___x_9633_ = lean_uint32_dec_le(v_leadByte_9575_, v___x_9632_);
if (v___x_9633_ == 0)
{
goto v___jp_9622_;
}
else
{
uint32_t v___x_9634_;
v___x_9634_ = 2;
v___y_9609_ = v___x_9634_;
goto v___jp_9608_;
}
}
}
else
{
uint32_t v___x_9635_;
v___x_9635_ = 1;
v___y_9609_ = v___x_9635_;
goto v___jp_9608_;
}
v___jp_9578_:
{
uint64_t v___x_9579_; uint64_t v___x_9580_; uint64_t v___x_9581_;
v___x_9579_ = lean_uint32_to_uint64(v_utf16Units_9576_);
v___x_9580_ = 32ULL;
v___x_9581_ = lean_uint64_shift_left(v___x_9579_, v___x_9580_);
return v___x_9581_;
}
v___jp_9582_:
{
uint32_t v___x_9585_; uint8_t v___x_9586_;
v___x_9585_ = 0;
v___x_9586_ = lean_uint32_dec_eq(v___y_9583_, v___x_9585_);
if (v___x_9586_ == 0)
{
uint64_t v___x_9587_; uint64_t v___x_9588_; uint64_t v___x_9589_; uint64_t v___x_9590_; uint8_t v___x_9591_;
v___x_9587_ = lean_uint32_to_uint64(v_byteLen_9574_);
v___x_9588_ = lean_uint32_to_uint64(v_byteIdx_9573_);
v___x_9589_ = lean_uint32_to_uint64(v___y_9583_);
v___x_9590_ = lean_uint64_add(v___x_9588_, v___x_9589_);
v___x_9591_ = lean_uint64_dec_lt(v___x_9587_, v___x_9590_);
if (v___x_9591_ == 0)
{
uint64_t v___x_9592_; uint64_t v___x_9593_; uint64_t v___x_9594_; uint64_t v___x_9595_; uint8_t v___x_9596_;
v___x_9592_ = lean_uint32_to_uint64(v_maxUtf16Units_9577_);
v___x_9593_ = lean_uint32_to_uint64(v_utf16Units_9576_);
v___x_9594_ = lean_uint32_to_uint64(v___y_9584_);
v___x_9595_ = lean_uint64_add(v___x_9593_, v___x_9594_);
v___x_9596_ = lean_uint64_dec_lt(v___x_9592_, v___x_9595_);
if (v___x_9596_ == 0)
{
uint32_t v_nextU16_9597_; uint32_t v___x_9598_; uint32_t v___x_9599_; uint32_t v___x_9600_; uint32_t v___x_9601_; uint32_t v_lo32_9602_; uint64_t v___x_9603_; uint64_t v___x_9604_; uint64_t v___x_9605_; uint64_t v___x_9606_; uint64_t v___x_9607_;
v_nextU16_9597_ = lean_uint32_add(v_utf16Units_9576_, v___y_9584_);
v___x_9598_ = 256;
v___x_9599_ = lean_uint32_lor(v___y_9583_, v___x_9598_);
v___x_9600_ = 16;
v___x_9601_ = lean_uint32_shift_left(v___y_9584_, v___x_9600_);
v_lo32_9602_ = lean_uint32_lor(v___x_9599_, v___x_9601_);
v___x_9603_ = lean_uint32_to_uint64(v_lo32_9602_);
v___x_9604_ = lean_uint32_to_uint64(v_nextU16_9597_);
v___x_9605_ = 32ULL;
v___x_9606_ = lean_uint64_shift_left(v___x_9604_, v___x_9605_);
v___x_9607_ = lean_uint64_lor(v___x_9603_, v___x_9606_);
return v___x_9607_;
}
else
{
goto v___jp_9578_;
}
}
else
{
goto v___jp_9578_;
}
}
else
{
goto v___jp_9578_;
}
}
v___jp_9608_:
{
uint32_t v___x_9610_; uint8_t v___x_9611_;
v___x_9610_ = 4;
v___x_9611_ = lean_uint32_dec_eq(v___y_9609_, v___x_9610_);
if (v___x_9611_ == 0)
{
uint32_t v___x_9612_;
v___x_9612_ = 1;
v___y_9583_ = v___y_9609_;
v___y_9584_ = v___x_9612_;
goto v___jp_9582_;
}
else
{
uint32_t v___x_9613_;
v___x_9613_ = 2;
v___y_9583_ = v___y_9609_;
v___y_9584_ = v___x_9613_;
goto v___jp_9582_;
}
}
v___jp_9614_:
{
uint32_t v___x_9615_;
v___x_9615_ = 0;
v___y_9609_ = v___x_9615_;
goto v___jp_9608_;
}
v___jp_9616_:
{
uint32_t v___x_9617_; uint8_t v___x_9618_;
v___x_9617_ = 240;
v___x_9618_ = lean_uint32_dec_le(v___x_9617_, v_leadByte_9575_);
if (v___x_9618_ == 0)
{
goto v___jp_9614_;
}
else
{
uint32_t v___x_9619_; uint8_t v___x_9620_;
v___x_9619_ = 244;
v___x_9620_ = lean_uint32_dec_le(v_leadByte_9575_, v___x_9619_);
if (v___x_9620_ == 0)
{
goto v___jp_9614_;
}
else
{
uint32_t v___x_9621_;
v___x_9621_ = 4;
v___y_9609_ = v___x_9621_;
goto v___jp_9608_;
}
}
}
v___jp_9622_:
{
uint32_t v___x_9623_; uint8_t v___x_9624_;
v___x_9623_ = 224;
v___x_9624_ = lean_uint32_dec_le(v___x_9623_, v_leadByte_9575_);
if (v___x_9624_ == 0)
{
goto v___jp_9616_;
}
else
{
uint32_t v___x_9625_; uint8_t v___x_9626_;
v___x_9625_ = 239;
v___x_9626_ = lean_uint32_dec_le(v_leadByte_9575_, v___x_9625_);
if (v___x_9626_ == 0)
{
goto v___jp_9616_;
}
else
{
uint32_t v___x_9627_;
v___x_9627_ = 3;
v___y_9609_ = v___x_9627_;
goto v___jp_9608_;
}
}
}
}
}

LEAN_EXPORT uint8_t orb_model_account_admit(uint32_t v_candId_9648_, uint8_t v_ineligible_9649_, uint8_t v_entitlement_9650_, uint8_t v_requireEntitled_9651_){
_start:
{
uint32_t v___x_9652_; uint8_t v___x_9653_;
v___x_9652_ = 0;
v___x_9653_ = lean_uint32_dec_eq(v_candId_9648_, v___x_9652_);
if (v___x_9653_ == 0)
{
uint8_t v___x_9654_; uint8_t v___x_9655_;
v___x_9654_ = 0;
v___x_9655_ = lean_uint8_dec_eq(v_ineligible_9649_, v___x_9654_);
if (v___x_9655_ == 0)
{
return v___x_9654_;
}
else
{
uint8_t v___x_9656_; uint8_t v___x_9657_;
v___x_9656_ = 2;
v___x_9657_ = lean_uint8_dec_eq(v_entitlement_9650_, v___x_9656_);
if (v___x_9657_ == 0)
{
uint8_t v___x_9658_; uint8_t v___x_9659_;
v___x_9658_ = 1;
v___x_9659_ = lean_uint8_dec_eq(v_entitlement_9650_, v___x_9658_);
if (v___x_9659_ == 0)
{
return v___x_9654_;
}
else
{
uint8_t v___x_9660_;
v___x_9660_ = lean_uint8_dec_eq(v_requireEntitled_9651_, v___x_9654_);
if (v___x_9660_ == 0)
{
return v___x_9654_;
}
else
{
return v___x_9658_;
}
}
}
else
{
uint8_t v___x_9661_;
v___x_9661_ = 1;
return v___x_9661_;
}
}
}
else
{
uint8_t v___x_9662_;
v___x_9662_ = 0;
return v___x_9662_;
}
}
}

LEAN_EXPORT uint64_t orb_model_account_score(uint32_t v_candId_9673_, uint8_t v_ineligible_9674_, uint8_t v_entitlement_9675_, uint8_t v_requireEntitled_9676_, uint8_t v_hasPoolQuota_9677_, uint32_t v_priorityRank_9678_, uint32_t v_usableInSecs_9679_){
_start:
{
uint64_t v___y_9681_; uint64_t v___y_9682_; uint64_t v___y_9683_; uint64_t v___y_9684_; uint64_t v___y_9689_; uint64_t v___y_9690_; uint64_t v___y_9691_; uint64_t v___y_9697_; uint8_t v___y_9706_; uint32_t v___x_9714_; uint8_t v___x_9715_;
v___x_9714_ = 0;
v___x_9715_ = lean_uint32_dec_eq(v_candId_9673_, v___x_9714_);
if (v___x_9715_ == 0)
{
uint8_t v___x_9716_; uint8_t v___x_9717_;
v___x_9716_ = 0;
v___x_9717_ = lean_uint8_dec_eq(v_ineligible_9674_, v___x_9716_);
if (v___x_9717_ == 0)
{
v___y_9706_ = v___x_9716_;
goto v___jp_9705_;
}
else
{
uint8_t v___x_9718_; uint8_t v___x_9719_;
v___x_9718_ = 2;
v___x_9719_ = lean_uint8_dec_eq(v_entitlement_9675_, v___x_9718_);
if (v___x_9719_ == 0)
{
uint8_t v___x_9720_; uint8_t v___x_9721_;
v___x_9720_ = 1;
v___x_9721_ = lean_uint8_dec_eq(v_entitlement_9675_, v___x_9720_);
if (v___x_9721_ == 0)
{
v___y_9706_ = v___x_9716_;
goto v___jp_9705_;
}
else
{
uint8_t v___x_9722_;
v___x_9722_ = lean_uint8_dec_eq(v_requireEntitled_9676_, v___x_9716_);
if (v___x_9722_ == 0)
{
v___y_9706_ = v___x_9716_;
goto v___jp_9705_;
}
else
{
v___y_9706_ = v___x_9720_;
goto v___jp_9705_;
}
}
}
else
{
uint8_t v___x_9723_;
v___x_9723_ = 1;
v___y_9706_ = v___x_9723_;
goto v___jp_9705_;
}
}
}
else
{
uint8_t v___x_9724_;
v___x_9724_ = 0;
v___y_9706_ = v___x_9724_;
goto v___jp_9705_;
}
v___jp_9680_:
{
uint64_t v___x_9685_; uint64_t v___x_9686_; uint64_t v___x_9687_;
v___x_9685_ = lean_uint64_lor(v___y_9682_, v___y_9683_);
v___x_9686_ = lean_uint64_lor(v___x_9685_, v___y_9681_);
v___x_9687_ = lean_uint64_lor(v___x_9686_, v___y_9684_);
return v___x_9687_;
}
v___jp_9688_:
{
uint32_t v___x_9692_; uint8_t v___x_9693_;
v___x_9692_ = 65535;
v___x_9693_ = lean_uint32_dec_le(v_priorityRank_9678_, v___x_9692_);
if (v___x_9693_ == 0)
{
uint64_t v___x_9694_;
v___x_9694_ = 65535ULL;
v___y_9681_ = v___y_9691_;
v___y_9682_ = v___y_9689_;
v___y_9683_ = v___y_9690_;
v___y_9684_ = v___x_9694_;
goto v___jp_9680_;
}
else
{
uint64_t v___x_9695_;
v___x_9695_ = lean_uint32_to_uint64(v_priorityRank_9678_);
v___y_9681_ = v___y_9691_;
v___y_9682_ = v___y_9689_;
v___y_9683_ = v___y_9690_;
v___y_9684_ = v___x_9695_;
goto v___jp_9680_;
}
}
v___jp_9696_:
{
uint8_t v___x_9698_; uint8_t v___x_9699_;
v___x_9698_ = 1;
v___x_9699_ = lean_uint8_dec_eq(v_hasPoolQuota_9677_, v___x_9698_);
if (v___x_9699_ == 0)
{
uint64_t v___x_9700_; uint64_t v___x_9701_; uint64_t v___x_9702_; uint64_t v___x_9703_;
v___x_9700_ = 562949953421312ULL;
v___x_9701_ = lean_uint32_to_uint64(v_usableInSecs_9679_);
v___x_9702_ = 16ULL;
v___x_9703_ = lean_uint64_shift_left(v___x_9701_, v___x_9702_);
v___y_9689_ = v___y_9697_;
v___y_9690_ = v___x_9700_;
v___y_9691_ = v___x_9703_;
goto v___jp_9688_;
}
else
{
uint64_t v___x_9704_;
v___x_9704_ = 0ULL;
v___y_9689_ = v___y_9697_;
v___y_9690_ = v___x_9704_;
v___y_9691_ = v___x_9704_;
goto v___jp_9688_;
}
}
v___jp_9705_:
{
uint8_t v___x_9707_; uint8_t v___x_9708_;
v___x_9707_ = 0;
v___x_9708_ = lean_uint8_dec_eq(v___y_9706_, v___x_9707_);
if (v___x_9708_ == 0)
{
uint8_t v___x_9709_; uint8_t v___x_9710_;
v___x_9709_ = 2;
v___x_9710_ = lean_uint8_dec_eq(v_entitlement_9675_, v___x_9709_);
if (v___x_9710_ == 0)
{
uint64_t v___x_9711_;
v___x_9711_ = 1125899906842624ULL;
v___y_9697_ = v___x_9711_;
goto v___jp_9696_;
}
else
{
uint64_t v___x_9712_;
v___x_9712_ = 0ULL;
v___y_9697_ = v___x_9712_;
goto v___jp_9696_;
}
}
else
{
uint64_t v___x_9713_;
v___x_9713_ = 18446744073709551615ULL;
return v___x_9713_;
}
}
}
}

LEAN_EXPORT uint64_t orb_epoch_fence_step(uint64_t v_durableOwnerEpoch_9741_, uint64_t v_liveOwnerEpoch_9742_, uint64_t v_durableRunGeneration_9743_, uint64_t v_liveRunGeneration_9744_, uint64_t v_durableBootEpoch_9745_, uint64_t v_liveBootEpoch_9746_, uint32_t v_durableRevision_9747_, uint32_t v_liveRevision_9748_, uint64_t v_writerOwnerEpoch_9749_){
_start:
{
uint32_t v___y_9751_; uint32_t v___y_9752_; uint32_t v___y_9759_; uint8_t v___y_9767_; uint8_t v___x_9785_;
v___x_9785_ = lean_uint64_dec_eq(v_writerOwnerEpoch_9749_, v_durableOwnerEpoch_9741_);
if (v___x_9785_ == 0)
{
v___y_9767_ = v___x_9785_;
goto v___jp_9766_;
}
else
{
uint8_t v___x_9786_;
v___x_9786_ = lean_uint64_dec_eq(v_writerOwnerEpoch_9749_, v_liveOwnerEpoch_9742_);
v___y_9767_ = v___x_9786_;
goto v___jp_9766_;
}
v___jp_9750_:
{
uint64_t v___x_9753_; uint64_t v___x_9754_; uint64_t v___x_9755_; uint64_t v___x_9756_; uint64_t v___x_9757_;
v___x_9753_ = lean_uint32_to_uint64(v___y_9751_);
v___x_9754_ = lean_uint32_to_uint64(v___y_9752_);
v___x_9755_ = 32ULL;
v___x_9756_ = lean_uint64_shift_left(v___x_9754_, v___x_9755_);
v___x_9757_ = lean_uint64_lor(v___x_9753_, v___x_9756_);
return v___x_9757_;
}
v___jp_9758_:
{
uint32_t v___x_9760_; uint8_t v___x_9761_;
v___x_9760_ = 257;
v___x_9761_ = lean_uint32_dec_eq(v___y_9759_, v___x_9760_);
if (v___x_9761_ == 0)
{
v___y_9751_ = v___y_9759_;
v___y_9752_ = v_durableRevision_9747_;
goto v___jp_9750_;
}
else
{
uint32_t v___x_9762_; uint32_t v___x_9763_;
v___x_9762_ = 1;
v___x_9763_ = lean_uint32_add(v_durableRevision_9747_, v___x_9762_);
v___y_9751_ = v___y_9759_;
v___y_9752_ = v___x_9763_;
goto v___jp_9750_;
}
}
v___jp_9764_:
{
uint32_t v___x_9765_;
v___x_9765_ = 0;
v___y_9759_ = v___x_9765_;
goto v___jp_9758_;
}
v___jp_9766_:
{
uint64_t v___x_9768_; uint8_t v___x_9769_;
v___x_9768_ = 0ULL;
v___x_9769_ = lean_uint64_dec_eq(v_durableOwnerEpoch_9741_, v___x_9768_);
if (v___x_9769_ == 0)
{
uint8_t v_runOk_9770_; uint8_t v___x_9771_;
v_runOk_9770_ = lean_uint64_dec_eq(v_liveRunGeneration_9744_, v_durableRunGeneration_9743_);
v___x_9771_ = lean_uint64_dec_eq(v_durableRunGeneration_9743_, v___x_9768_);
if (v___x_9771_ == 0)
{
uint8_t v_bootOk_9772_; uint8_t v___x_9773_;
v_bootOk_9772_ = lean_uint64_dec_eq(v_liveBootEpoch_9746_, v_durableBootEpoch_9745_);
v___x_9773_ = lean_uint64_dec_eq(v_durableBootEpoch_9745_, v___x_9768_);
if (v___x_9773_ == 0)
{
uint8_t v_revMatch_9774_; uint32_t v___x_9775_; uint8_t v_revRoom_9776_; uint32_t v___x_9777_; uint8_t v___x_9778_;
v_revMatch_9774_ = lean_uint32_dec_eq(v_liveRevision_9748_, v_durableRevision_9747_);
v___x_9775_ = 4294967295;
v_revRoom_9776_ = lean_uint32_dec_lt(v_durableRevision_9747_, v___x_9775_);
v___x_9777_ = 0;
v___x_9778_ = lean_uint32_dec_eq(v_durableRevision_9747_, v___x_9777_);
if (v___x_9778_ == 0)
{
if (v___y_9767_ == 0)
{
uint32_t v___x_9779_;
v___x_9779_ = 5;
v___y_9759_ = v___x_9779_;
goto v___jp_9758_;
}
else
{
if (v_revMatch_9774_ == 0)
{
uint32_t v___x_9780_;
v___x_9780_ = 2;
v___y_9759_ = v___x_9780_;
goto v___jp_9758_;
}
else
{
if (v_runOk_9770_ == 0)
{
uint32_t v___x_9781_;
v___x_9781_ = 3;
v___y_9759_ = v___x_9781_;
goto v___jp_9758_;
}
else
{
if (v_bootOk_9772_ == 0)
{
uint32_t v___x_9782_;
v___x_9782_ = 4;
v___y_9759_ = v___x_9782_;
goto v___jp_9758_;
}
else
{
if (v_revRoom_9776_ == 0)
{
uint32_t v___x_9783_;
v___x_9783_ = 6;
v___y_9759_ = v___x_9783_;
goto v___jp_9758_;
}
else
{
uint32_t v___x_9784_;
v___x_9784_ = 257;
v___y_9759_ = v___x_9784_;
goto v___jp_9758_;
}
}
}
}
}
}
else
{
goto v___jp_9764_;
}
}
else
{
goto v___jp_9764_;
}
}
else
{
goto v___jp_9764_;
}
}
else
{
goto v___jp_9764_;
}
}
}
}

LEAN_EXPORT uint64_t orb_effect_outbox_step(uint8_t v_phase_9807_, uint8_t v_delivered_9808_, uint8_t v_op_9809_, uint8_t v_fenceMatches_9810_, uint64_t v_attemptEpoch_9811_, uint64_t v_nodeBootEpoch_9812_){
_start:
{
uint8_t v___y_9814_; uint32_t v___y_9815_; uint8_t v___y_9823_; uint8_t v___y_9826_; uint8_t v___y_9827_; uint8_t v___y_9828_; uint8_t v___y_9829_; uint8_t v___y_9830_; uint8_t v___y_9831_; uint8_t v___y_9832_; uint8_t v___y_9842_; uint8_t v___y_9843_; uint8_t v___y_9844_; uint8_t v___y_9845_; uint8_t v___y_9846_; uint8_t v___y_9847_; uint8_t v___x_9850_; uint8_t v___y_9852_; uint8_t v___y_9853_; uint8_t v___y_9854_; uint8_t v___y_9855_; uint8_t v___y_9856_; uint8_t v___y_9857_; uint8_t v___y_9862_; uint8_t v___y_9863_; uint8_t v___y_9864_; uint8_t v___y_9865_; uint8_t v___y_9876_; uint8_t v___x_9900_;
v___x_9850_ = 1;
v___x_9900_ = lean_uint8_dec_eq(v_fenceMatches_9810_, v___x_9850_);
if (v___x_9900_ == 0)
{
v___y_9876_ = v___x_9900_;
goto v___jp_9875_;
}
else
{
uint8_t v___x_9901_;
v___x_9901_ = lean_uint64_dec_eq(v_attemptEpoch_9811_, v_nodeBootEpoch_9812_);
if (v___x_9901_ == 0)
{
v___y_9876_ = v___x_9901_;
goto v___jp_9875_;
}
else
{
uint64_t v___x_9902_; uint8_t v___x_9903_;
v___x_9902_ = 0ULL;
v___x_9903_ = lean_uint64_dec_eq(v_attemptEpoch_9811_, v___x_9902_);
if (v___x_9903_ == 0)
{
v___y_9876_ = v___x_9901_;
goto v___jp_9875_;
}
else
{
uint8_t v___x_9904_;
v___x_9904_ = 0;
v___y_9876_ = v___x_9904_;
goto v___jp_9875_;
}
}
}
v___jp_9813_:
{
uint64_t v___x_9816_; uint32_t v___x_9817_; uint64_t v___x_9818_; uint64_t v___x_9819_; uint64_t v___x_9820_; uint64_t v___x_9821_;
v___x_9816_ = lean_uint32_to_uint64(v___y_9815_);
v___x_9817_ = lean_uint8_to_uint32(v___y_9814_);
v___x_9818_ = lean_uint32_to_uint64(v___x_9817_);
v___x_9819_ = 32ULL;
v___x_9820_ = lean_uint64_shift_left(v___x_9818_, v___x_9819_);
v___x_9821_ = lean_uint64_lor(v___x_9816_, v___x_9820_);
return v___x_9821_;
}
v___jp_9822_:
{
uint32_t v___x_9824_;
v___x_9824_ = 0;
v___y_9814_ = v___y_9823_;
v___y_9815_ = v___x_9824_;
goto v___jp_9813_;
}
v___jp_9825_:
{
if (v___y_9830_ == 0)
{
if (v___y_9829_ == 0)
{
v___y_9823_ = v___y_9828_;
goto v___jp_9822_;
}
else
{
if (v___y_9827_ == 0)
{
v___y_9823_ = v___y_9828_;
goto v___jp_9822_;
}
else
{
if (v___y_9832_ == 0)
{
if (v___y_9826_ == 0)
{
uint32_t v___x_9833_;
v___x_9833_ = 2;
v___y_9814_ = v___y_9828_;
v___y_9815_ = v___x_9833_;
goto v___jp_9813_;
}
else
{
uint32_t v___x_9834_; uint32_t v___x_9835_; uint32_t v___x_9836_; uint32_t v___x_9837_; uint32_t v___x_9838_;
v___x_9834_ = 257;
v___x_9835_ = lean_uint8_to_uint32(v___y_9831_);
v___x_9836_ = 16;
v___x_9837_ = lean_uint32_shift_left(v___x_9835_, v___x_9836_);
v___x_9838_ = lean_uint32_lor(v___x_9834_, v___x_9837_);
v___y_9814_ = v___y_9828_;
v___y_9815_ = v___x_9838_;
goto v___jp_9813_;
}
}
else
{
uint32_t v___x_9839_;
v___x_9839_ = 3;
v___y_9814_ = v___y_9828_;
v___y_9815_ = v___x_9839_;
goto v___jp_9813_;
}
}
}
}
else
{
uint32_t v___x_9840_;
v___x_9840_ = 4;
v___y_9814_ = v___y_9828_;
v___y_9815_ = v___x_9840_;
goto v___jp_9813_;
}
}
v___jp_9841_:
{
uint8_t v___x_9848_; uint8_t v___x_9849_;
v___x_9848_ = 4;
v___x_9849_ = lean_uint8_dec_eq(v_phase_9807_, v___x_9848_);
v___y_9826_ = v___y_9843_;
v___y_9827_ = v___y_9842_;
v___y_9828_ = v___y_9844_;
v___y_9829_ = v___y_9845_;
v___y_9830_ = v___y_9846_;
v___y_9831_ = v___y_9847_;
v___y_9832_ = v___x_9849_;
goto v___jp_9825_;
}
v___jp_9851_:
{
uint8_t v___x_9858_;
v___x_9858_ = lean_uint8_dec_eq(v_op_9809_, v___x_9850_);
if (v___x_9858_ == 0)
{
uint8_t v___x_9859_; uint8_t v___x_9860_;
v___x_9859_ = 2;
v___x_9860_ = lean_uint8_dec_eq(v_op_9809_, v___x_9859_);
if (v___x_9860_ == 0)
{
v___y_9826_ = v___y_9853_;
v___y_9827_ = v___y_9852_;
v___y_9828_ = v___y_9857_;
v___y_9829_ = v___y_9854_;
v___y_9830_ = v___y_9855_;
v___y_9831_ = v___y_9856_;
v___y_9832_ = v___x_9860_;
goto v___jp_9825_;
}
else
{
v___y_9842_ = v___y_9852_;
v___y_9843_ = v___y_9853_;
v___y_9844_ = v___y_9857_;
v___y_9845_ = v___y_9854_;
v___y_9846_ = v___y_9855_;
v___y_9847_ = v___y_9856_;
goto v___jp_9841_;
}
}
else
{
v___y_9842_ = v___y_9852_;
v___y_9843_ = v___y_9853_;
v___y_9844_ = v___y_9857_;
v___y_9845_ = v___y_9854_;
v___y_9846_ = v___y_9855_;
v___y_9847_ = v___y_9856_;
goto v___jp_9841_;
}
}
v___jp_9861_:
{
uint8_t v___x_9866_;
v___x_9866_ = lean_uint8_dec_eq(v___y_9865_, v_phase_9807_);
if (v___x_9866_ == 0)
{
uint8_t v___x_9867_; uint8_t v___x_9868_; uint8_t v___x_9869_;
v___x_9867_ = 1;
v___x_9868_ = 2;
v___x_9869_ = lean_uint8_dec_eq(v___y_9865_, v___x_9868_);
if (v___x_9869_ == 0)
{
uint8_t v___x_9870_; uint8_t v___x_9871_;
v___x_9870_ = 0;
v___x_9871_ = lean_uint8_dec_eq(v___y_9865_, v___x_9870_);
if (v___x_9871_ == 0)
{
uint8_t v___x_9872_; uint8_t v___x_9873_;
v___x_9872_ = 3;
v___x_9873_ = lean_uint8_dec_eq(v___y_9865_, v___x_9872_);
if (v___x_9873_ == 0)
{
v___y_9852_ = v___y_9862_;
v___y_9853_ = v___x_9867_;
v___y_9854_ = v___y_9863_;
v___y_9855_ = v___y_9864_;
v___y_9856_ = v___y_9865_;
v___y_9857_ = v_delivered_9808_;
goto v___jp_9851_;
}
else
{
v___y_9852_ = v___y_9862_;
v___y_9853_ = v___x_9867_;
v___y_9854_ = v___y_9863_;
v___y_9855_ = v___y_9864_;
v___y_9856_ = v___y_9865_;
v___y_9857_ = v___x_9870_;
goto v___jp_9851_;
}
}
else
{
v___y_9852_ = v___y_9862_;
v___y_9853_ = v___x_9867_;
v___y_9854_ = v___y_9863_;
v___y_9855_ = v___y_9864_;
v___y_9856_ = v___y_9865_;
v___y_9857_ = v___x_9870_;
goto v___jp_9851_;
}
}
else
{
v___y_9852_ = v___y_9862_;
v___y_9853_ = v___x_9867_;
v___y_9854_ = v___y_9863_;
v___y_9855_ = v___y_9864_;
v___y_9856_ = v___y_9865_;
v___y_9857_ = v___x_9850_;
goto v___jp_9851_;
}
}
else
{
uint8_t v___x_9874_;
v___x_9874_ = 0;
v___y_9852_ = v___y_9862_;
v___y_9853_ = v___x_9874_;
v___y_9854_ = v___y_9863_;
v___y_9855_ = v___y_9864_;
v___y_9856_ = v___y_9865_;
v___y_9857_ = v_delivered_9808_;
goto v___jp_9851_;
}
}
v___jp_9875_:
{
uint8_t v___x_9877_; uint8_t v_phaseOk_9878_; uint8_t v_opOk_9879_;
v___x_9877_ = 5;
v_phaseOk_9878_ = lean_uint8_dec_le(v_phase_9807_, v___x_9877_);
v_opOk_9879_ = lean_uint8_dec_le(v_op_9809_, v___x_9877_);
if (v___y_9876_ == 0)
{
uint8_t v___x_9880_;
v___x_9880_ = 1;
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9880_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
uint8_t v___x_9881_;
v___x_9881_ = 0;
if (v_phaseOk_9878_ == 0)
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
if (v_opOk_9879_ == 0)
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
uint8_t v___x_9882_; uint8_t v___x_9883_;
v___x_9882_ = 0;
v___x_9883_ = lean_uint8_dec_eq(v_op_9809_, v___x_9882_);
if (v___x_9883_ == 0)
{
uint8_t v___x_9884_;
v___x_9884_ = lean_uint8_dec_eq(v_op_9809_, v___x_9850_);
if (v___x_9884_ == 0)
{
uint8_t v___x_9885_; uint8_t v___x_9886_;
v___x_9885_ = 2;
v___x_9886_ = lean_uint8_dec_eq(v_op_9809_, v___x_9885_);
if (v___x_9886_ == 0)
{
uint8_t v___x_9887_; uint8_t v___x_9888_;
v___x_9887_ = 3;
v___x_9888_ = lean_uint8_dec_eq(v_op_9809_, v___x_9887_);
if (v___x_9888_ == 0)
{
uint8_t v___x_9889_; uint8_t v___x_9890_;
v___x_9889_ = 4;
v___x_9890_ = lean_uint8_dec_eq(v_op_9809_, v___x_9889_);
if (v___x_9890_ == 0)
{
uint8_t v___x_9891_;
v___x_9891_ = lean_uint8_dec_eq(v_op_9809_, v___x_9877_);
if (v___x_9891_ == 0)
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
uint8_t v___x_9892_;
v___x_9892_ = lean_uint8_dec_eq(v_phase_9807_, v___x_9889_);
if (v___x_9892_ == 0)
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v___x_9877_;
goto v___jp_9861_;
}
}
}
else
{
uint8_t v___x_9893_;
v___x_9893_ = lean_uint8_dec_eq(v_phase_9807_, v___x_9850_);
if (v___x_9893_ == 0)
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v___x_9889_;
goto v___jp_9861_;
}
}
}
else
{
uint8_t v___x_9894_;
v___x_9894_ = lean_uint8_dec_eq(v_phase_9807_, v___x_9850_);
if (v___x_9894_ == 0)
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v___x_9887_;
goto v___jp_9861_;
}
}
}
else
{
uint8_t v___x_9895_;
v___x_9895_ = lean_uint8_dec_eq(v_phase_9807_, v___x_9850_);
if (v___x_9895_ == 0)
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v___x_9885_;
goto v___jp_9861_;
}
}
}
else
{
uint8_t v___x_9896_;
v___x_9896_ = lean_uint8_dec_eq(v_phase_9807_, v___x_9882_);
if (v___x_9896_ == 0)
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v___x_9850_;
goto v___jp_9861_;
}
}
}
else
{
uint8_t v___x_9897_; uint8_t v___x_9898_;
v___x_9897_ = 3;
v___x_9898_ = lean_uint8_dec_eq(v_phase_9807_, v___x_9897_);
if (v___x_9898_ == 0)
{
uint8_t v___x_9899_;
v___x_9899_ = lean_uint8_dec_eq(v_phase_9807_, v___x_9877_);
if (v___x_9899_ == 0)
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v_phase_9807_;
goto v___jp_9861_;
}
else
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v___x_9882_;
goto v___jp_9861_;
}
}
else
{
v___y_9862_ = v_opOk_9879_;
v___y_9863_ = v_phaseOk_9878_;
v___y_9864_ = v___x_9881_;
v___y_9865_ = v___x_9882_;
goto v___jp_9861_;
}
}
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_crash_boundary_step(uint32_t v_durableQueued_9919_, uint32_t v_durableAcked_9920_, uint64_t v_stateRevision_9921_, uint32_t v_volatileInFlight_9922_, uint64_t v_leaseBootEpoch_9923_, uint64_t v_nodeBootEpoch_9924_, uint32_t v_volatileLeaseOwner_9925_, uint32_t v_reqOwner_9926_){
_start:
{
uint32_t v___y_9928_; uint32_t v___y_9929_; uint32_t v___y_9936_; uint32_t v___y_9937_; uint32_t v___y_9938_; uint32_t v___y_9939_; uint8_t v___y_9943_; uint32_t v___y_9944_; uint32_t v___y_9945_; uint32_t v___y_9946_; uint8_t v___y_9947_; uint32_t v___y_9948_; uint8_t v___y_9956_; uint8_t v___y_9957_; uint32_t v___y_9958_; uint32_t v___y_9959_; uint8_t v___y_9960_; uint32_t v___y_9961_; uint8_t v___y_9964_; uint8_t v___y_9965_; uint32_t v___y_9966_; uint8_t v___y_9967_; uint32_t v___y_9968_; uint8_t v___y_9973_; uint8_t v___y_9974_; uint32_t v___y_9975_; uint32_t v___y_9976_; uint32_t v___y_9977_; uint8_t v___y_9980_; uint8_t v___y_9981_; uint32_t v___y_9982_; uint32_t v___y_9983_; uint32_t v___y_9984_; uint8_t v___y_9992_; uint32_t v___y_9993_; uint8_t v___y_9999_; uint8_t v___x_10001_;
v___x_10001_ = lean_uint32_dec_le(v_durableAcked_9920_, v_durableQueued_9919_);
if (v___x_10001_ == 0)
{
v___y_9999_ = v___x_10001_;
goto v___jp_9998_;
}
else
{
uint64_t v___x_10002_; uint8_t v___x_10003_;
v___x_10002_ = 0ULL;
v___x_10003_ = lean_uint64_dec_eq(v_stateRevision_9921_, v___x_10002_);
if (v___x_10003_ == 0)
{
uint32_t v___x_10004_;
v___x_10004_ = lean_uint32_sub(v_durableQueued_9919_, v_durableAcked_9920_);
v___y_9992_ = v___x_10001_;
v___y_9993_ = v___x_10004_;
goto v___jp_9991_;
}
else
{
uint8_t v___x_10005_;
v___x_10005_ = 0;
v___y_9999_ = v___x_10005_;
goto v___jp_9998_;
}
}
v___jp_9927_:
{
uint64_t v___x_9930_; uint64_t v___x_9931_; uint64_t v___x_9932_; uint64_t v___x_9933_; uint64_t v___x_9934_;
v___x_9930_ = lean_uint32_to_uint64(v___y_9929_);
v___x_9931_ = lean_uint32_to_uint64(v___y_9928_);
v___x_9932_ = 32ULL;
v___x_9933_ = lean_uint64_shift_left(v___x_9931_, v___x_9932_);
v___x_9934_ = lean_uint64_lor(v___x_9930_, v___x_9933_);
return v___x_9934_;
}
v___jp_9935_:
{
uint32_t v___x_9940_; uint32_t v___x_9941_;
v___x_9940_ = lean_uint32_lor(v___y_9939_, v___y_9938_);
v___x_9941_ = lean_uint32_lor(v___x_9940_, v___y_9936_);
v___y_9928_ = v___y_9937_;
v___y_9929_ = v___x_9941_;
goto v___jp_9927_;
}
v___jp_9942_:
{
if (v___y_9943_ == 0)
{
v___y_9928_ = v___y_9945_;
v___y_9929_ = v___y_9946_;
goto v___jp_9927_;
}
else
{
if (v___y_9947_ == 0)
{
uint8_t v___x_9949_;
v___x_9949_ = lean_uint32_dec_eq(v___y_9945_, v___y_9946_);
if (v___x_9949_ == 0)
{
uint32_t v___x_9950_;
v___x_9950_ = 3;
v___y_9936_ = v___y_9944_;
v___y_9937_ = v___y_9945_;
v___y_9938_ = v___y_9948_;
v___y_9939_ = v___x_9950_;
goto v___jp_9935_;
}
else
{
uint32_t v___x_9951_;
v___x_9951_ = 2;
v___y_9936_ = v___y_9944_;
v___y_9937_ = v___y_9945_;
v___y_9938_ = v___y_9948_;
v___y_9939_ = v___x_9951_;
goto v___jp_9935_;
}
}
else
{
uint32_t v___x_9952_; uint32_t v___x_9953_; uint32_t v___x_9954_;
v___x_9952_ = 257;
v___x_9953_ = lean_uint32_lor(v___x_9952_, v___y_9948_);
v___x_9954_ = lean_uint32_lor(v___x_9953_, v___y_9944_);
v___y_9928_ = v___y_9945_;
v___y_9929_ = v___x_9954_;
goto v___jp_9927_;
}
}
}
v___jp_9955_:
{
if (v___y_9956_ == 0)
{
v___y_9943_ = v___y_9957_;
v___y_9944_ = v___y_9961_;
v___y_9945_ = v___y_9958_;
v___y_9946_ = v___y_9959_;
v___y_9947_ = v___y_9960_;
v___y_9948_ = v___y_9959_;
goto v___jp_9942_;
}
else
{
uint32_t v___x_9962_;
v___x_9962_ = 512;
v___y_9943_ = v___y_9957_;
v___y_9944_ = v___y_9961_;
v___y_9945_ = v___y_9958_;
v___y_9946_ = v___y_9959_;
v___y_9947_ = v___y_9960_;
v___y_9948_ = v___x_9962_;
goto v___jp_9942_;
}
}
v___jp_9963_:
{
uint32_t v___x_9969_; uint8_t v___x_9970_;
v___x_9969_ = 0;
v___x_9970_ = lean_uint32_dec_eq(v___y_9968_, v___x_9969_);
if (v___x_9970_ == 0)
{
uint32_t v___x_9971_;
v___x_9971_ = 1024;
v___y_9956_ = v___y_9964_;
v___y_9957_ = v___y_9965_;
v___y_9958_ = v___y_9966_;
v___y_9959_ = v___x_9969_;
v___y_9960_ = v___y_9967_;
v___y_9961_ = v___x_9971_;
goto v___jp_9955_;
}
else
{
v___y_9956_ = v___y_9964_;
v___y_9957_ = v___y_9965_;
v___y_9958_ = v___y_9966_;
v___y_9959_ = v___x_9969_;
v___y_9960_ = v___y_9967_;
v___y_9961_ = v___x_9969_;
goto v___jp_9955_;
}
}
v___jp_9972_:
{
uint8_t v___x_9978_;
v___x_9978_ = lean_uint32_dec_lt(v___y_9975_, v___y_9977_);
if (v___x_9978_ == 0)
{
v___y_9964_ = v___y_9973_;
v___y_9965_ = v___y_9974_;
v___y_9966_ = v___y_9977_;
v___y_9967_ = v___x_9978_;
v___y_9968_ = v___y_9976_;
goto v___jp_9963_;
}
else
{
v___y_9964_ = v___y_9973_;
v___y_9965_ = v___y_9974_;
v___y_9966_ = v___y_9977_;
v___y_9967_ = v___x_9978_;
v___y_9968_ = v_reqOwner_9926_;
goto v___jp_9963_;
}
}
v___jp_9979_:
{
if (v___y_9981_ == 0)
{
v___y_9964_ = v___y_9980_;
v___y_9965_ = v___y_9981_;
v___y_9966_ = v___y_9983_;
v___y_9967_ = v___y_9981_;
v___y_9968_ = v___y_9982_;
goto v___jp_9963_;
}
else
{
uint32_t v___x_9985_; uint8_t v___x_9986_;
v___x_9985_ = 0;
v___x_9986_ = lean_uint32_dec_lt(v___x_9985_, v___y_9983_);
if (v___x_9986_ == 0)
{
v___y_9964_ = v___y_9980_;
v___y_9965_ = v___y_9981_;
v___y_9966_ = v___y_9983_;
v___y_9967_ = v___x_9986_;
v___y_9968_ = v___y_9982_;
goto v___jp_9963_;
}
else
{
uint8_t v___x_9987_;
v___x_9987_ = lean_uint32_dec_eq(v_reqOwner_9926_, v___x_9985_);
if (v___x_9987_ == 0)
{
uint8_t v___x_9988_;
v___x_9988_ = lean_uint32_dec_eq(v___y_9982_, v___x_9985_);
if (v___x_9988_ == 0)
{
uint8_t v___x_9989_;
v___x_9989_ = lean_uint32_dec_eq(v___y_9982_, v_reqOwner_9926_);
if (v___x_9989_ == 0)
{
v___y_9964_ = v___y_9980_;
v___y_9965_ = v___y_9981_;
v___y_9966_ = v___y_9983_;
v___y_9967_ = v___x_9989_;
v___y_9968_ = v___y_9982_;
goto v___jp_9963_;
}
else
{
v___y_9973_ = v___y_9980_;
v___y_9974_ = v___y_9981_;
v___y_9975_ = v___y_9984_;
v___y_9976_ = v___y_9982_;
v___y_9977_ = v___y_9983_;
goto v___jp_9972_;
}
}
else
{
v___y_9973_ = v___y_9980_;
v___y_9974_ = v___y_9981_;
v___y_9975_ = v___y_9984_;
v___y_9976_ = v___y_9982_;
v___y_9977_ = v___y_9983_;
goto v___jp_9972_;
}
}
else
{
uint8_t v___x_9990_;
v___x_9990_ = 0;
v___y_9964_ = v___y_9980_;
v___y_9965_ = v___y_9981_;
v___y_9966_ = v___y_9983_;
v___y_9967_ = v___x_9990_;
v___y_9968_ = v___y_9982_;
goto v___jp_9963_;
}
}
}
}
v___jp_9991_:
{
uint8_t v___x_9994_;
v___x_9994_ = lean_uint64_dec_eq(v_leaseBootEpoch_9923_, v_nodeBootEpoch_9924_);
if (v___x_9994_ == 0)
{
uint8_t v___x_9995_; uint32_t v___x_9996_;
v___x_9995_ = 1;
v___x_9996_ = 0;
v___y_9980_ = v___x_9995_;
v___y_9981_ = v___y_9992_;
v___y_9982_ = v___x_9996_;
v___y_9983_ = v___y_9993_;
v___y_9984_ = v___x_9996_;
goto v___jp_9979_;
}
else
{
uint8_t v___x_9997_;
v___x_9997_ = 0;
v___y_9980_ = v___x_9997_;
v___y_9981_ = v___y_9992_;
v___y_9982_ = v_volatileLeaseOwner_9925_;
v___y_9983_ = v___y_9993_;
v___y_9984_ = v_volatileInFlight_9922_;
goto v___jp_9979_;
}
}
v___jp_9998_:
{
uint32_t v___x_10000_;
v___x_10000_ = 0;
v___y_9992_ = v___y_9999_;
v___y_9993_ = v___x_10000_;
goto v___jp_9991_;
}
}
}

LEAN_EXPORT uint8_t orb_activation_rollback_admit(uint8_t v_currentStatus_10024_, uint8_t v_snapshotStatus_10025_, uint8_t v_hasActiveRun_10026_){
_start:
{
uint8_t v___x_10027_; uint8_t v___x_10028_;
v___x_10027_ = 0;
v___x_10028_ = lean_uint8_dec_eq(v_hasActiveRun_10026_, v___x_10027_);
if (v___x_10028_ == 0)
{
return v___x_10027_;
}
else
{
uint8_t v___x_10029_; uint8_t v___x_10030_;
v___x_10029_ = 10;
v___x_10030_ = lean_uint8_dec_le(v_currentStatus_10024_, v___x_10029_);
if (v___x_10030_ == 0)
{
return v___x_10027_;
}
else
{
uint8_t v___x_10031_;
v___x_10031_ = lean_uint8_dec_le(v_snapshotStatus_10025_, v___x_10029_);
if (v___x_10031_ == 0)
{
return v___x_10027_;
}
else
{
uint8_t v___x_10032_; uint8_t v___x_10033_;
v___x_10032_ = 3;
v___x_10033_ = lean_uint8_dec_eq(v_currentStatus_10024_, v___x_10032_);
if (v___x_10033_ == 0)
{
uint8_t v___x_10034_;
v___x_10034_ = lean_uint8_dec_eq(v_currentStatus_10024_, v___x_10027_);
if (v___x_10034_ == 0)
{
uint8_t v___x_10035_; uint8_t v___x_10036_;
v___x_10035_ = 1;
v___x_10036_ = lean_uint8_dec_eq(v_currentStatus_10024_, v___x_10035_);
if (v___x_10036_ == 0)
{
uint8_t v___x_10037_;
v___x_10037_ = lean_uint8_dec_eq(v_currentStatus_10024_, v_snapshotStatus_10025_);
if (v___x_10037_ == 0)
{
return v___x_10027_;
}
else
{
return v___x_10035_;
}
}
else
{
return v___x_10035_;
}
}
else
{
uint8_t v___x_10038_;
v___x_10038_ = 1;
return v___x_10038_;
}
}
else
{
return v___x_10027_;
}
}
}
}
}
}

LEAN_EXPORT uint32_t orb_remote_replay_step(uint8_t v_op_10047_, uint8_t v_isWaitingRemote_10048_, uint8_t v_waitMatches_10049_, uint8_t v_pastDeadline_10050_, uint8_t v_dispatchOutcome_10051_, uint8_t v_hasRecoveryHandle_10052_, uint8_t v_retryFitsDeadline_10053_, uint32_t v_retries_10054_, uint32_t v_maxRetries_10055_){
_start:
{
uint32_t v___y_10057_; uint8_t v___x_10060_; uint32_t v___y_10062_; uint8_t v___x_10068_;
v___x_10060_ = 1;
v___x_10068_ = lean_uint8_dec_eq(v_op_10047_, v___x_10060_);
if (v___x_10068_ == 0)
{
uint8_t v___x_10069_; uint8_t v___x_10070_;
v___x_10069_ = 0;
v___x_10070_ = lean_uint8_dec_eq(v_op_10047_, v___x_10069_);
if (v___x_10070_ == 0)
{
uint32_t v___x_10071_;
v___x_10071_ = 0;
return v___x_10071_;
}
else
{
uint8_t v___x_10072_;
v___x_10072_ = lean_uint8_dec_eq(v_waitMatches_10049_, v___x_10060_);
if (v___x_10072_ == 0)
{
uint32_t v___x_10073_;
v___x_10073_ = 0;
return v___x_10073_;
}
else
{
uint8_t v___x_10074_;
v___x_10074_ = lean_uint8_dec_eq(v_isWaitingRemote_10048_, v___x_10060_);
if (v___x_10074_ == 0)
{
uint32_t v___x_10075_;
v___x_10075_ = 257;
return v___x_10075_;
}
else
{
uint8_t v___x_10076_;
v___x_10076_ = lean_uint8_dec_eq(v_pastDeadline_10050_, v___x_10060_);
if (v___x_10076_ == 0)
{
uint8_t v___x_10077_;
v___x_10077_ = lean_uint8_dec_eq(v_dispatchOutcome_10051_, v___x_10069_);
if (v___x_10077_ == 0)
{
uint8_t v___x_10078_;
v___x_10078_ = lean_uint8_dec_eq(v_hasRecoveryHandle_10052_, v___x_10069_);
if (v___x_10078_ == 0)
{
uint32_t v___x_10079_;
v___x_10079_ = 512;
v___y_10062_ = v___x_10079_;
goto v___jp_10061_;
}
else
{
uint32_t v___x_10080_;
v___x_10080_ = 1536;
v___y_10062_ = v___x_10080_;
goto v___jp_10061_;
}
}
else
{
uint32_t v___x_10081_;
v___x_10081_ = 259;
return v___x_10081_;
}
}
else
{
uint32_t v___x_10082_;
v___x_10082_ = 258;
return v___x_10082_;
}
}
}
}
}
else
{
uint8_t v___x_10083_;
v___x_10083_ = lean_uint8_dec_eq(v_isWaitingRemote_10048_, v___x_10060_);
if (v___x_10083_ == 0)
{
uint32_t v___x_10084_;
v___x_10084_ = 0;
return v___x_10084_;
}
else
{
uint8_t v___x_10085_;
v___x_10085_ = lean_uint8_dec_eq(v_waitMatches_10049_, v___x_10060_);
if (v___x_10085_ == 0)
{
uint32_t v___x_10086_;
v___x_10086_ = 0;
return v___x_10086_;
}
else
{
uint8_t v___x_10087_; uint8_t v___x_10088_;
v___x_10087_ = 0;
v___x_10088_ = lean_uint8_dec_eq(v_hasRecoveryHandle_10052_, v___x_10087_);
if (v___x_10088_ == 0)
{
uint32_t v___x_10089_;
v___x_10089_ = 0;
return v___x_10089_;
}
else
{
uint8_t v___x_10090_;
v___x_10090_ = lean_uint8_dec_eq(v_pastDeadline_10050_, v___x_10060_);
if (v___x_10090_ == 0)
{
uint32_t v___x_10091_;
v___x_10091_ = 0;
return v___x_10091_;
}
else
{
uint8_t v___x_10092_;
v___x_10092_ = lean_uint8_dec_eq(v_dispatchOutcome_10051_, v___x_10060_);
if (v___x_10092_ == 0)
{
uint32_t v___x_10093_;
v___x_10093_ = 0;
return v___x_10093_;
}
else
{
uint32_t v___x_10094_;
v___x_10094_ = 262;
return v___x_10094_;
}
}
}
}
}
}
v___jp_10056_:
{
uint32_t v___x_10058_; uint32_t v___x_10059_;
v___x_10058_ = 261;
v___x_10059_ = lean_uint32_lor(v___x_10058_, v___y_10057_);
return v___x_10059_;
}
v___jp_10061_:
{
uint8_t v___x_10063_;
v___x_10063_ = lean_uint8_dec_eq(v_dispatchOutcome_10051_, v___x_10060_);
if (v___x_10063_ == 0)
{
v___y_10057_ = v___y_10062_;
goto v___jp_10056_;
}
else
{
uint8_t v___x_10064_;
v___x_10064_ = lean_uint32_dec_lt(v_retries_10054_, v_maxRetries_10055_);
if (v___x_10064_ == 0)
{
v___y_10057_ = v___y_10062_;
goto v___jp_10056_;
}
else
{
uint8_t v___x_10065_;
v___x_10065_ = lean_uint8_dec_eq(v_retryFitsDeadline_10053_, v___x_10060_);
if (v___x_10065_ == 0)
{
v___y_10057_ = v___y_10062_;
goto v___jp_10056_;
}
else
{
uint32_t v___x_10066_; uint32_t v___x_10067_;
v___x_10066_ = 260;
v___x_10067_ = lean_uint32_lor(v___x_10066_, v___y_10062_);
return v___x_10067_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_memory_tool_gate(uint8_t v_opKind_10115_, uint8_t v_callerRole_10116_, uint8_t v_isExternalSession_10117_, uint8_t v_bunkerState_10118_, uint8_t v_onManagedNode_10119_, uint8_t v_hasProjectMemorySkill_10120_, uint8_t v_hasSecretAccess_10121_, uint8_t v_bankKind_10122_, uint32_t v_requestedLimit_10123_, uint32_t v_maxLimit_10124_, uint32_t v_requestedTokens_10125_, uint32_t v_maxTokens_10126_){
_start:
{
uint8_t v___x_10127_; uint8_t v___y_10129_; uint8_t v___y_10130_; uint8_t v___y_10131_; uint8_t v___y_10132_; uint8_t v___y_10138_; uint8_t v___y_10139_; uint8_t v___y_10140_; uint8_t v___y_10150_; uint8_t v___x_10156_;
v___x_10127_ = 1;
v___x_10156_ = lean_uint8_dec_eq(v_callerRole_10116_, v___x_10127_);
if (v___x_10156_ == 0)
{
uint8_t v___x_10157_; uint8_t v___x_10158_;
v___x_10157_ = 2;
v___x_10158_ = lean_uint8_dec_eq(v_callerRole_10116_, v___x_10157_);
if (v___x_10158_ == 0)
{
uint8_t v___x_10159_; uint8_t v___x_10160_;
v___x_10159_ = 0;
v___x_10160_ = lean_uint8_dec_eq(v_callerRole_10116_, v___x_10159_);
if (v___x_10160_ == 0)
{
v___y_10150_ = v___x_10160_;
goto v___jp_10149_;
}
else
{
uint8_t v___x_10161_;
v___x_10161_ = lean_uint8_dec_eq(v_isExternalSession_10117_, v___x_10159_);
if (v___x_10161_ == 0)
{
goto v___jp_10154_;
}
else
{
uint8_t v___x_10162_;
v___x_10162_ = lean_uint8_dec_eq(v_hasProjectMemorySkill_10120_, v___x_10127_);
if (v___x_10162_ == 0)
{
goto v___jp_10154_;
}
else
{
v___y_10150_ = v___x_10162_;
goto v___jp_10149_;
}
}
}
}
else
{
v___y_10150_ = v___x_10158_;
goto v___jp_10149_;
}
}
else
{
v___y_10150_ = v___x_10156_;
goto v___jp_10149_;
}
v___jp_10128_:
{
uint8_t v___x_10133_; uint8_t v___x_10134_;
v___x_10133_ = 3;
v___x_10134_ = lean_uint8_dec_le(v_opKind_10115_, v___x_10133_);
if (v___x_10134_ == 0)
{
return v___y_10131_;
}
else
{
uint8_t v___x_10135_;
v___x_10135_ = lean_uint8_dec_le(v_bankKind_10122_, v___x_10127_);
if (v___x_10135_ == 0)
{
return v___y_10131_;
}
else
{
uint8_t v___x_10136_;
v___x_10136_ = lean_uint8_dec_eq(v_onManagedNode_10119_, v___y_10131_);
if (v___x_10136_ == 0)
{
return v___y_10131_;
}
else
{
if (v___y_10130_ == 0)
{
return v___y_10131_;
}
else
{
if (v___y_10129_ == 0)
{
return v___y_10131_;
}
else
{
if (v___y_10132_ == 0)
{
return v___y_10131_;
}
else
{
return v___x_10127_;
}
}
}
}
}
}
}
v___jp_10137_:
{
uint32_t v___x_10141_; uint8_t v___x_10142_;
v___x_10141_ = 1;
v___x_10142_ = lean_uint32_dec_le(v___x_10141_, v_maxLimit_10124_);
if (v___x_10142_ == 0)
{
v___y_10129_ = v___y_10138_;
v___y_10130_ = v___y_10140_;
v___y_10131_ = v___y_10139_;
v___y_10132_ = v___x_10142_;
goto v___jp_10128_;
}
else
{
uint8_t v___x_10143_;
v___x_10143_ = lean_uint32_dec_le(v___x_10141_, v_requestedLimit_10123_);
if (v___x_10143_ == 0)
{
v___y_10129_ = v___y_10138_;
v___y_10130_ = v___y_10140_;
v___y_10131_ = v___y_10139_;
v___y_10132_ = v___x_10143_;
goto v___jp_10128_;
}
else
{
uint8_t v___x_10144_;
v___x_10144_ = lean_uint32_dec_le(v_requestedLimit_10123_, v_maxLimit_10124_);
if (v___x_10144_ == 0)
{
v___y_10129_ = v___y_10138_;
v___y_10130_ = v___y_10140_;
v___y_10131_ = v___y_10139_;
v___y_10132_ = v___x_10144_;
goto v___jp_10128_;
}
else
{
uint32_t v___x_10145_; uint8_t v___x_10146_;
v___x_10145_ = 256;
v___x_10146_ = lean_uint32_dec_le(v___x_10145_, v_maxTokens_10126_);
if (v___x_10146_ == 0)
{
v___y_10129_ = v___y_10138_;
v___y_10130_ = v___y_10140_;
v___y_10131_ = v___y_10139_;
v___y_10132_ = v___x_10146_;
goto v___jp_10128_;
}
else
{
uint8_t v___x_10147_;
v___x_10147_ = lean_uint32_dec_le(v___x_10141_, v_requestedTokens_10125_);
if (v___x_10147_ == 0)
{
v___y_10129_ = v___y_10138_;
v___y_10130_ = v___y_10140_;
v___y_10131_ = v___y_10139_;
v___y_10132_ = v___x_10147_;
goto v___jp_10128_;
}
else
{
uint8_t v___x_10148_;
v___x_10148_ = lean_uint32_dec_le(v_requestedTokens_10125_, v_maxTokens_10126_);
v___y_10129_ = v___y_10138_;
v___y_10130_ = v___y_10140_;
v___y_10131_ = v___y_10139_;
v___y_10132_ = v___x_10148_;
goto v___jp_10128_;
}
}
}
}
}
}
v___jp_10149_:
{
uint8_t v___x_10151_; uint8_t v___x_10152_;
v___x_10151_ = 0;
v___x_10152_ = lean_uint8_dec_eq(v_isExternalSession_10117_, v___x_10151_);
if (v___x_10152_ == 0)
{
uint8_t v___x_10153_;
v___x_10153_ = lean_uint8_dec_eq(v_bunkerState_10118_, v___x_10151_);
v___y_10138_ = v___y_10150_;
v___y_10139_ = v___x_10151_;
v___y_10140_ = v___x_10153_;
goto v___jp_10137_;
}
else
{
v___y_10138_ = v___y_10150_;
v___y_10139_ = v___x_10151_;
v___y_10140_ = v___x_10152_;
goto v___jp_10137_;
}
}
v___jp_10154_:
{
uint8_t v___x_10155_;
v___x_10155_ = lean_uint8_dec_eq(v_hasSecretAccess_10121_, v___x_10127_);
v___y_10150_ = v___x_10155_;
goto v___jp_10149_;
}
}
}

LEAN_EXPORT uint8_t orb_upload_cleanup_gate(uint8_t v_hasValidUuid_10189_, uint8_t v_isSharedLibraryArchive_10190_, uint8_t v_isExpiredForGc_10191_){
_start:
{
uint8_t v___x_10192_; uint8_t v___x_10193_;
v___x_10192_ = 1;
v___x_10193_ = lean_uint8_dec_eq(v_hasValidUuid_10189_, v___x_10192_);
if (v___x_10193_ == 0)
{
uint8_t v___x_10194_;
v___x_10194_ = 0;
return v___x_10194_;
}
else
{
uint8_t v___x_10195_; uint8_t v___x_10196_;
v___x_10195_ = 0;
v___x_10196_ = lean_uint8_dec_eq(v_isSharedLibraryArchive_10190_, v___x_10195_);
if (v___x_10196_ == 0)
{
uint8_t v___x_10197_;
v___x_10197_ = lean_uint8_dec_eq(v_isExpiredForGc_10191_, v___x_10192_);
if (v___x_10197_ == 0)
{
return v___x_10195_;
}
else
{
return v___x_10192_;
}
}
else
{
return v___x_10192_;
}
}
}
}

LEAN_EXPORT uint8_t orb_proxy_exhaustion_step(uint32_t v_rateLimitCount_10206_, uint32_t v_paymentRequiredCount_10207_, uint32_t v_clientAuthErrorCount_10208_, uint32_t v_serverErrorCount_10209_, uint32_t v_transportValidationCount_10210_, uint8_t v_hasContextOverflow_10211_){
_start:
{
uint32_t v___x_10212_; uint8_t v___y_10218_; uint8_t v___y_10222_; uint8_t v___y_10223_; uint8_t v___y_10227_; uint8_t v___y_10228_; uint8_t v___y_10231_; uint8_t v___y_10234_; uint8_t v___y_10235_; uint8_t v___y_10238_; uint8_t v___y_10239_; uint8_t v___y_10243_; uint8_t v___y_10246_; uint8_t v___y_10247_; uint8_t v___x_10265_;
v___x_10212_ = 0;
v___x_10265_ = lean_uint32_dec_eq(v_rateLimitCount_10206_, v___x_10212_);
if (v___x_10265_ == 0)
{
goto v___jp_10249_;
}
else
{
uint8_t v___x_10266_;
v___x_10266_ = lean_uint32_dec_eq(v_paymentRequiredCount_10207_, v___x_10212_);
if (v___x_10266_ == 0)
{
goto v___jp_10249_;
}
else
{
uint8_t v___x_10267_;
v___x_10267_ = lean_uint32_dec_eq(v_clientAuthErrorCount_10208_, v___x_10212_);
if (v___x_10267_ == 0)
{
goto v___jp_10249_;
}
else
{
uint8_t v___x_10268_;
v___x_10268_ = lean_uint32_dec_eq(v_serverErrorCount_10209_, v___x_10212_);
if (v___x_10268_ == 0)
{
goto v___jp_10249_;
}
else
{
uint8_t v___x_10269_;
v___x_10269_ = 1;
return v___x_10269_;
}
}
}
}
v___jp_10213_:
{
uint8_t v___x_10214_;
v___x_10214_ = lean_uint32_dec_eq(v_rateLimitCount_10206_, v___x_10212_);
if (v___x_10214_ == 0)
{
uint8_t v___x_10215_;
v___x_10215_ = 7;
return v___x_10215_;
}
else
{
uint8_t v___x_10216_;
v___x_10216_ = 6;
return v___x_10216_;
}
}
v___jp_10217_:
{
uint8_t v___x_10219_;
v___x_10219_ = lean_uint32_dec_eq(v_serverErrorCount_10209_, v___x_10212_);
if (v___x_10219_ == 0)
{
goto v___jp_10213_;
}
else
{
if (v___y_10218_ == 0)
{
uint8_t v___x_10220_;
v___x_10220_ = 7;
return v___x_10220_;
}
else
{
goto v___jp_10213_;
}
}
}
v___jp_10221_:
{
if (v___y_10223_ == 0)
{
v___y_10218_ = v___y_10222_;
goto v___jp_10217_;
}
else
{
uint8_t v___x_10224_;
v___x_10224_ = lean_uint32_dec_eq(v_serverErrorCount_10209_, v___x_10212_);
if (v___x_10224_ == 0)
{
v___y_10218_ = v___x_10224_;
goto v___jp_10217_;
}
else
{
uint8_t v___x_10225_;
v___x_10225_ = 5;
return v___x_10225_;
}
}
}
v___jp_10226_:
{
if (v___y_10228_ == 0)
{
v___y_10222_ = v___y_10227_;
v___y_10223_ = v___y_10227_;
goto v___jp_10221_;
}
else
{
uint8_t v___x_10229_;
v___x_10229_ = lean_uint32_dec_eq(v_rateLimitCount_10206_, v___x_10212_);
v___y_10222_ = v___y_10227_;
v___y_10223_ = v___x_10229_;
goto v___jp_10221_;
}
}
v___jp_10230_:
{
uint8_t v___x_10232_;
v___x_10232_ = lean_uint32_dec_eq(v_paymentRequiredCount_10207_, v___x_10212_);
v___y_10227_ = v___y_10231_;
v___y_10228_ = v___x_10232_;
goto v___jp_10226_;
}
v___jp_10233_:
{
uint8_t v___x_10236_;
v___x_10236_ = lean_uint32_dec_eq(v_clientAuthErrorCount_10208_, v___x_10212_);
if (v___x_10236_ == 0)
{
v___y_10231_ = v___y_10234_;
goto v___jp_10230_;
}
else
{
if (v___y_10235_ == 0)
{
v___y_10227_ = v___y_10234_;
v___y_10228_ = v___y_10234_;
goto v___jp_10226_;
}
else
{
v___y_10231_ = v___y_10234_;
goto v___jp_10230_;
}
}
}
v___jp_10237_:
{
if (v___y_10239_ == 0)
{
v___y_10234_ = v___y_10238_;
v___y_10235_ = v___y_10238_;
goto v___jp_10233_;
}
else
{
uint8_t v___x_10240_;
v___x_10240_ = lean_uint32_dec_eq(v_serverErrorCount_10209_, v___x_10212_);
if (v___x_10240_ == 0)
{
v___y_10234_ = v___y_10238_;
v___y_10235_ = v___x_10240_;
goto v___jp_10233_;
}
else
{
uint8_t v___x_10241_;
v___x_10241_ = 4;
return v___x_10241_;
}
}
}
v___jp_10242_:
{
uint8_t v___x_10244_;
v___x_10244_ = lean_uint32_dec_eq(v_rateLimitCount_10206_, v___x_10212_);
v___y_10238_ = v___y_10243_;
v___y_10239_ = v___x_10244_;
goto v___jp_10237_;
}
v___jp_10245_:
{
uint8_t v___x_10248_;
v___x_10248_ = lean_uint32_dec_eq(v_paymentRequiredCount_10207_, v___x_10212_);
if (v___x_10248_ == 0)
{
v___y_10243_ = v___y_10246_;
goto v___jp_10242_;
}
else
{
if (v___y_10247_ == 0)
{
v___y_10238_ = v___y_10246_;
v___y_10239_ = v___y_10246_;
goto v___jp_10237_;
}
else
{
v___y_10243_ = v___y_10246_;
goto v___jp_10242_;
}
}
}
v___jp_10249_:
{
uint64_t v___x_10250_; uint64_t v___x_10251_; uint64_t v___x_10252_; uint64_t v___x_10253_; uint64_t v___x_10254_; uint64_t v___x_10255_; uint64_t v_attempted_10256_; uint64_t v___x_10257_; uint8_t v___x_10258_;
v___x_10250_ = lean_uint32_to_uint64(v_rateLimitCount_10206_);
v___x_10251_ = lean_uint32_to_uint64(v_paymentRequiredCount_10207_);
v___x_10252_ = lean_uint64_add(v___x_10250_, v___x_10251_);
v___x_10253_ = lean_uint32_to_uint64(v_clientAuthErrorCount_10208_);
v___x_10254_ = lean_uint64_add(v___x_10252_, v___x_10253_);
v___x_10255_ = lean_uint32_to_uint64(v_serverErrorCount_10209_);
v_attempted_10256_ = lean_uint64_add(v___x_10254_, v___x_10255_);
v___x_10257_ = lean_uint32_to_uint64(v_transportValidationCount_10210_);
v___x_10258_ = lean_uint64_dec_eq(v___x_10257_, v_attempted_10256_);
if (v___x_10258_ == 0)
{
uint8_t v___x_10259_; uint8_t v___x_10260_;
v___x_10259_ = 1;
v___x_10260_ = lean_uint8_dec_eq(v_hasContextOverflow_10211_, v___x_10259_);
if (v___x_10260_ == 0)
{
v___y_10246_ = v___x_10258_;
v___y_10247_ = v___x_10258_;
goto v___jp_10245_;
}
else
{
uint8_t v___x_10261_;
v___x_10261_ = lean_uint32_dec_eq(v_rateLimitCount_10206_, v___x_10212_);
if (v___x_10261_ == 0)
{
v___y_10246_ = v___x_10258_;
v___y_10247_ = v___x_10258_;
goto v___jp_10245_;
}
else
{
uint8_t v___x_10262_;
v___x_10262_ = lean_uint32_dec_eq(v_paymentRequiredCount_10207_, v___x_10212_);
if (v___x_10262_ == 0)
{
v___y_10246_ = v___x_10258_;
v___y_10247_ = v___x_10262_;
goto v___jp_10245_;
}
else
{
uint8_t v___x_10263_;
v___x_10263_ = 3;
return v___x_10263_;
}
}
}
}
else
{
uint8_t v___x_10264_;
v___x_10264_ = 2;
return v___x_10264_;
}
}
}
}

LEAN_EXPORT uint8_t orb_composer_default_step(uint8_t v_hasExplicitChoice_10284_, uint8_t v_hasPinnedContext_10285_, uint8_t v_hermesAvailable_10286_, uint8_t v_hasNativeHarness_10287_){
_start:
{
uint8_t v___x_10288_; uint8_t v___x_10293_;
v___x_10288_ = 1;
v___x_10293_ = lean_uint8_dec_eq(v_hasExplicitChoice_10284_, v___x_10288_);
if (v___x_10293_ == 0)
{
uint8_t v___x_10294_; uint8_t v___x_10295_;
v___x_10294_ = 0;
v___x_10295_ = lean_uint8_dec_eq(v_hasPinnedContext_10285_, v___x_10294_);
if (v___x_10295_ == 0)
{
goto v___jp_10289_;
}
else
{
uint8_t v___x_10296_;
v___x_10296_ = lean_uint8_dec_eq(v_hermesAvailable_10286_, v___x_10288_);
if (v___x_10296_ == 0)
{
goto v___jp_10289_;
}
else
{
return v___x_10288_;
}
}
}
else
{
uint8_t v___x_10297_;
v___x_10297_ = 0;
return v___x_10297_;
}
v___jp_10289_:
{
uint8_t v___x_10290_;
v___x_10290_ = lean_uint8_dec_eq(v_hasNativeHarness_10287_, v___x_10288_);
if (v___x_10290_ == 0)
{
uint8_t v___x_10291_;
v___x_10291_ = 3;
return v___x_10291_;
}
else
{
uint8_t v___x_10292_;
v___x_10292_ = 2;
return v___x_10292_;
}
}
}
}

LEAN_EXPORT uint32_t orb_cloud_handoff_step(uint8_t v_sourceIsCloud_10308_, uint8_t v_isSideQuestion_10309_, uint8_t v_targetIsNative_10310_, uint8_t v_hasHistoryTurns_10311_, uint8_t v_targetPlacementValid_10312_){
_start:
{
uint8_t v___x_10313_; uint8_t v___x_10314_;
v___x_10313_ = 1;
v___x_10314_ = lean_uint8_dec_eq(v_targetIsNative_10310_, v___x_10313_);
if (v___x_10314_ == 0)
{
uint32_t v___x_10315_;
v___x_10315_ = 0;
return v___x_10315_;
}
else
{
uint8_t v___x_10316_;
v___x_10316_ = lean_uint8_dec_eq(v_targetPlacementValid_10312_, v___x_10313_);
if (v___x_10316_ == 0)
{
uint32_t v___x_10317_;
v___x_10317_ = 0;
return v___x_10317_;
}
else
{
uint8_t v___x_10318_;
v___x_10318_ = lean_uint8_dec_eq(v_sourceIsCloud_10308_, v___x_10313_);
if (v___x_10318_ == 0)
{
uint32_t v___x_10319_;
v___x_10319_ = 65537;
return v___x_10319_;
}
else
{
uint8_t v___x_10320_; uint8_t v___x_10321_;
v___x_10320_ = 0;
v___x_10321_ = lean_uint8_dec_eq(v_isSideQuestion_10309_, v___x_10320_);
if (v___x_10321_ == 0)
{
uint32_t v___x_10322_;
v___x_10322_ = 0;
return v___x_10322_;
}
else
{
uint8_t v___x_10323_;
v___x_10323_ = lean_uint8_dec_eq(v_hasHistoryTurns_10311_, v___x_10313_);
if (v___x_10323_ == 0)
{
uint32_t v___x_10324_;
v___x_10324_ = 0;
return v___x_10324_;
}
else
{
uint32_t v___x_10325_;
v___x_10325_ = 16777473;
return v___x_10325_;
}
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_fast_poll_delay_ms(uint8_t v_isStopping_10338_, uint64_t v_elapsedMs_10339_, uint32_t v_consecutiveFailures_10340_){
_start:
{
uint32_t v___x_10341_; uint8_t v___x_10342_;
v___x_10341_ = 4;
v___x_10342_ = lean_uint32_dec_le(v___x_10341_, v_consecutiveFailures_10340_);
if (v___x_10342_ == 0)
{
uint32_t v___x_10343_; uint8_t v___x_10344_;
v___x_10343_ = 3;
v___x_10344_ = lean_uint32_dec_eq(v_consecutiveFailures_10340_, v___x_10343_);
if (v___x_10344_ == 0)
{
uint32_t v___x_10345_; uint8_t v___x_10346_;
v___x_10345_ = 2;
v___x_10346_ = lean_uint32_dec_eq(v_consecutiveFailures_10340_, v___x_10345_);
if (v___x_10346_ == 0)
{
uint32_t v___x_10347_; uint8_t v___x_10348_;
v___x_10347_ = 1;
v___x_10348_ = lean_uint32_dec_eq(v_consecutiveFailures_10340_, v___x_10347_);
if (v___x_10348_ == 0)
{
uint8_t v___x_10349_; uint8_t v___x_10350_;
v___x_10349_ = 1;
v___x_10350_ = lean_uint8_dec_eq(v_isStopping_10338_, v___x_10349_);
if (v___x_10350_ == 0)
{
uint64_t v___x_10351_; uint8_t v___x_10352_;
v___x_10351_ = 4000ULL;
v___x_10352_ = lean_uint64_dec_lt(v_elapsedMs_10339_, v___x_10351_);
if (v___x_10352_ == 0)
{
uint64_t v___x_10353_; uint8_t v___x_10354_;
v___x_10353_ = 15000ULL;
v___x_10354_ = lean_uint64_dec_lt(v_elapsedMs_10339_, v___x_10353_);
if (v___x_10354_ == 0)
{
uint64_t v___x_10355_;
v___x_10355_ = 500ULL;
return v___x_10355_;
}
else
{
uint64_t v___x_10356_;
v___x_10356_ = 200ULL;
return v___x_10356_;
}
}
else
{
uint64_t v___x_10357_;
v___x_10357_ = 80ULL;
return v___x_10357_;
}
}
else
{
uint64_t v___x_10358_;
v___x_10358_ = 500ULL;
return v___x_10358_;
}
}
else
{
uint64_t v___x_10359_;
v___x_10359_ = 1000ULL;
return v___x_10359_;
}
}
else
{
uint64_t v___x_10360_;
v___x_10360_ = 2000ULL;
return v___x_10360_;
}
}
else
{
uint64_t v___x_10361_;
v___x_10361_ = 4000ULL;
return v___x_10361_;
}
}
else
{
uint64_t v___x_10362_;
v___x_10362_ = 5000ULL;
return v___x_10362_;
}
}
}

LEAN_EXPORT uint8_t orb_mcp_preflight_cache_gate(uint8_t v_hasCached_10371_, uint8_t v_identityMatches_10372_, uint8_t v_contractMatches_10373_, uint8_t v_sessionUnexpired_10374_, uint64_t v_ageSecs_10375_, uint64_t v_maxTtlSecs_10376_){
_start:
{
uint8_t v___x_10377_; uint8_t v___x_10378_;
v___x_10377_ = 1;
v___x_10378_ = lean_uint8_dec_eq(v_hasCached_10371_, v___x_10377_);
if (v___x_10378_ == 0)
{
uint8_t v___x_10379_;
v___x_10379_ = 0;
return v___x_10379_;
}
else
{
uint8_t v___x_10380_;
v___x_10380_ = lean_uint8_dec_eq(v_identityMatches_10372_, v___x_10377_);
if (v___x_10380_ == 0)
{
uint8_t v___x_10381_;
v___x_10381_ = 0;
return v___x_10381_;
}
else
{
uint8_t v___x_10382_;
v___x_10382_ = lean_uint8_dec_eq(v_contractMatches_10373_, v___x_10377_);
if (v___x_10382_ == 0)
{
uint8_t v___x_10383_;
v___x_10383_ = 0;
return v___x_10383_;
}
else
{
uint8_t v___x_10384_;
v___x_10384_ = lean_uint8_dec_eq(v_sessionUnexpired_10374_, v___x_10377_);
if (v___x_10384_ == 0)
{
uint8_t v___x_10385_;
v___x_10385_ = 0;
return v___x_10385_;
}
else
{
uint64_t v___x_10386_; uint8_t v___x_10387_;
v___x_10386_ = 1ULL;
v___x_10387_ = lean_uint64_dec_le(v___x_10386_, v_maxTtlSecs_10376_);
if (v___x_10387_ == 0)
{
uint8_t v___x_10388_;
v___x_10388_ = 0;
return v___x_10388_;
}
else
{
uint64_t v___x_10389_; uint8_t v___x_10390_;
v___x_10389_ = 300ULL;
v___x_10390_ = lean_uint64_dec_le(v_maxTtlSecs_10376_, v___x_10389_);
if (v___x_10390_ == 0)
{
uint8_t v___x_10391_;
v___x_10391_ = 0;
return v___x_10391_;
}
else
{
uint8_t v___x_10392_;
v___x_10392_ = lean_uint64_dec_le(v_ageSecs_10375_, v_maxTtlSecs_10376_);
if (v___x_10392_ == 0)
{
uint8_t v___x_10393_;
v___x_10393_ = 0;
return v___x_10393_;
}
else
{
return v___x_10377_;
}
}
}
}
}
}
}
}
}

LEAN_EXPORT uint32_t orb_codex_goal_launch_step(uint8_t v_isGoalRequest_10408_, uint8_t v_hasNonEmptyObjective_10409_, uint8_t v_hasImages_10410_, uint8_t v_hasExplicitCyber_10411_, uint8_t v_hasChatGptAuth_10412_, uint8_t v_modelCompatible_10413_, uint8_t v_accountSupportsProgram_10414_, uint8_t v_resumedGoalActive_10415_, uint8_t v_hasRetiredAlias_10416_){
_start:
{
uint32_t v___y_10418_; uint8_t v___x_10421_; uint8_t v___y_10423_; uint32_t v___y_10424_; uint8_t v___y_10430_; uint8_t v___y_10431_; uint32_t v___y_10432_; uint8_t v___y_10444_; uint8_t v___y_10445_; uint8_t v___x_10447_;
v___x_10421_ = 0;
v___x_10447_ = lean_uint8_dec_eq(v_isGoalRequest_10408_, v___x_10421_);
if (v___x_10447_ == 0)
{
uint8_t v___x_10448_;
v___x_10448_ = 1;
v___y_10444_ = v___x_10448_;
v___y_10445_ = v___x_10448_;
goto v___jp_10443_;
}
else
{
uint8_t v___x_10449_; uint8_t v___x_10450_;
v___x_10449_ = 0;
v___x_10450_ = lean_uint8_dec_eq(v_resumedGoalActive_10415_, v___x_10421_);
if (v___x_10450_ == 0)
{
v___y_10444_ = v___x_10449_;
v___y_10445_ = v___x_10447_;
goto v___jp_10443_;
}
else
{
uint32_t v___x_10451_;
v___x_10451_ = 0;
v___y_10430_ = v___x_10449_;
v___y_10431_ = v___x_10449_;
v___y_10432_ = v___x_10451_;
goto v___jp_10429_;
}
}
v___jp_10417_:
{
uint32_t v___x_10419_; uint32_t v___x_10420_;
v___x_10419_ = 256;
v___x_10420_ = lean_uint32_lor(v___x_10419_, v___y_10418_);
return v___x_10420_;
}
v___jp_10422_:
{
if (v___y_10423_ == 0)
{
v___y_10418_ = v___y_10424_;
goto v___jp_10417_;
}
else
{
uint8_t v___x_10425_;
v___x_10425_ = lean_uint8_dec_eq(v_hasNonEmptyObjective_10409_, v___x_10421_);
if (v___x_10425_ == 0)
{
uint8_t v___x_10426_;
v___x_10426_ = lean_uint8_dec_eq(v_hasImages_10410_, v___x_10421_);
if (v___x_10426_ == 0)
{
uint32_t v___x_10427_;
v___x_10427_ = 7;
return v___x_10427_;
}
else
{
v___y_10418_ = v___y_10424_;
goto v___jp_10417_;
}
}
else
{
uint32_t v___x_10428_;
v___x_10428_ = 6;
return v___x_10428_;
}
}
}
v___jp_10429_:
{
uint8_t v___x_10433_;
v___x_10433_ = lean_uint8_dec_eq(v_hasRetiredAlias_10416_, v___x_10421_);
if (v___x_10433_ == 0)
{
uint32_t v___x_10434_;
v___x_10434_ = 1;
return v___x_10434_;
}
else
{
uint8_t v___x_10435_;
v___x_10435_ = lean_uint8_dec_eq(v_modelCompatible_10413_, v___x_10421_);
if (v___x_10435_ == 0)
{
uint8_t v___x_10436_;
v___x_10436_ = lean_uint8_dec_eq(v_hasExplicitCyber_10411_, v___x_10421_);
if (v___x_10436_ == 0)
{
uint8_t v___x_10437_;
v___x_10437_ = lean_uint8_dec_eq(v_hasChatGptAuth_10412_, v___x_10421_);
if (v___x_10437_ == 0)
{
uint8_t v___x_10438_;
v___x_10438_ = lean_uint8_dec_eq(v_accountSupportsProgram_10414_, v___x_10421_);
if (v___x_10438_ == 0)
{
if (v___y_10431_ == 0)
{
v___y_10423_ = v___y_10430_;
v___y_10424_ = v___y_10432_;
goto v___jp_10422_;
}
else
{
uint32_t v___x_10439_;
v___x_10439_ = 5;
return v___x_10439_;
}
}
else
{
uint32_t v___x_10440_;
v___x_10440_ = 4;
return v___x_10440_;
}
}
else
{
uint32_t v___x_10441_;
v___x_10441_ = 3;
return v___x_10441_;
}
}
else
{
v___y_10423_ = v___y_10430_;
v___y_10424_ = v___y_10432_;
goto v___jp_10422_;
}
}
else
{
uint32_t v___x_10442_;
v___x_10442_ = 2;
return v___x_10442_;
}
}
}
v___jp_10443_:
{
uint32_t v___x_10446_;
v___x_10446_ = 512;
v___y_10430_ = v___y_10444_;
v___y_10431_ = v___y_10445_;
v___y_10432_ = v___x_10446_;
goto v___jp_10429_;
}
}
}

LEAN_EXPORT uint8_t orb_codex_goal_preact_filter(uint8_t v_msgKind_10472_, uint8_t v_isRequest_10473_, uint8_t v_sameThread_10474_, uint8_t v_hasTurnId_10475_, uint8_t v_threadAlreadyActive_10476_, uint8_t v_goalGetWasNull_10477_, uint8_t v_snapshotMatchesGoalGet_10478_){
_start:
{
uint8_t v___x_10479_; uint8_t v___y_10481_; uint8_t v___x_10485_;
v___x_10479_ = 0;
v___x_10485_ = lean_uint8_dec_eq(v_isRequest_10473_, v___x_10479_);
if (v___x_10485_ == 0)
{
return v___x_10479_;
}
else
{
uint8_t v___x_10486_;
v___x_10486_ = lean_uint8_dec_eq(v_sameThread_10474_, v___x_10479_);
if (v___x_10486_ == 0)
{
uint8_t v___x_10487_;
v___x_10487_ = lean_uint8_dec_eq(v_hasTurnId_10475_, v___x_10479_);
if (v___x_10487_ == 0)
{
return v___x_10479_;
}
else
{
uint8_t v___x_10488_;
v___x_10488_ = lean_uint8_dec_eq(v_threadAlreadyActive_10476_, v___x_10479_);
if (v___x_10488_ == 0)
{
return v___x_10479_;
}
else
{
uint8_t v___x_10489_; uint8_t v___x_10490_;
v___x_10489_ = 2;
v___x_10490_ = lean_uint8_dec_eq(v_msgKind_10472_, v___x_10489_);
if (v___x_10490_ == 0)
{
v___y_10481_ = v___x_10486_;
goto v___jp_10480_;
}
else
{
uint8_t v___x_10491_;
v___x_10491_ = lean_uint8_dec_eq(v_goalGetWasNull_10477_, v___x_10479_);
if (v___x_10491_ == 0)
{
uint8_t v___x_10492_;
v___x_10492_ = 1;
return v___x_10492_;
}
else
{
v___y_10481_ = v___x_10486_;
goto v___jp_10480_;
}
}
}
}
}
else
{
return v___x_10479_;
}
}
v___jp_10480_:
{
uint8_t v___x_10482_; uint8_t v___x_10483_;
v___x_10482_ = 1;
v___x_10483_ = lean_uint8_dec_eq(v_msgKind_10472_, v___x_10482_);
if (v___x_10483_ == 0)
{
return v___x_10479_;
}
else
{
uint8_t v___x_10484_;
v___x_10484_ = lean_uint8_dec_eq(v_snapshotMatchesGoalGet_10478_, v___x_10479_);
if (v___x_10484_ == 0)
{
return v___x_10482_;
}
else
{
if (v___y_10481_ == 0)
{
return v___x_10479_;
}
else
{
return v___x_10482_;
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_skill_slash_step(uint8_t v_harnessKind_10509_, uint8_t v_isDelivered_10510_, uint8_t v_alreadySelected_10511_, uint8_t v_nameCharsValid_10512_, uint32_t v_nameLen_10513_, uint32_t v_maxNameLen_10514_, uint32_t v_selectedCount_10515_, uint32_t v_maxSelected_10516_){
_start:
{
uint32_t v___y_10530_; uint32_t v___x_10544_; uint8_t v___x_10545_;
v___x_10544_ = 0;
v___x_10545_ = lean_uint32_dec_eq(v_nameLen_10513_, v___x_10544_);
if (v___x_10545_ == 0)
{
uint8_t v___x_10546_;
v___x_10546_ = lean_uint32_dec_eq(v_maxNameLen_10514_, v___x_10544_);
if (v___x_10546_ == 0)
{
uint8_t v___x_10547_;
v___x_10547_ = lean_uint32_dec_lt(v_maxNameLen_10514_, v_nameLen_10513_);
if (v___x_10547_ == 0)
{
uint8_t v___x_10548_; uint8_t v___x_10549_;
v___x_10548_ = 0;
v___x_10549_ = lean_uint8_dec_eq(v_nameCharsValid_10512_, v___x_10548_);
if (v___x_10549_ == 0)
{
uint8_t v___x_10550_;
v___x_10550_ = lean_uint8_dec_eq(v_isDelivered_10510_, v___x_10548_);
if (v___x_10550_ == 0)
{
uint8_t v___x_10551_;
v___x_10551_ = lean_uint8_dec_eq(v_alreadySelected_10511_, v___x_10548_);
if (v___x_10551_ == 0)
{
uint64_t v___x_10552_; uint64_t v___x_10553_; uint64_t v___x_10554_; uint64_t v___x_10555_; uint64_t v___x_10556_;
v___x_10552_ = 4ULL;
v___x_10553_ = lean_uint32_to_uint64(v_selectedCount_10515_);
v___x_10554_ = 32ULL;
v___x_10555_ = lean_uint64_shift_left(v___x_10553_, v___x_10554_);
v___x_10556_ = lean_uint64_lor(v___x_10552_, v___x_10555_);
return v___x_10556_;
}
else
{
uint8_t v___x_10557_;
v___x_10557_ = lean_uint32_dec_eq(v_maxSelected_10516_, v___x_10544_);
if (v___x_10557_ == 0)
{
uint8_t v___x_10558_;
v___x_10558_ = lean_uint32_dec_le(v_maxSelected_10516_, v_selectedCount_10515_);
if (v___x_10558_ == 0)
{
uint8_t v___x_10559_; uint8_t v___x_10560_;
v___x_10559_ = 1;
v___x_10560_ = lean_uint8_dec_eq(v_harnessKind_10509_, v___x_10559_);
if (v___x_10560_ == 0)
{
uint8_t v___x_10561_; uint8_t v___x_10562_;
v___x_10561_ = 2;
v___x_10562_ = lean_uint8_dec_eq(v_harnessKind_10509_, v___x_10561_);
if (v___x_10562_ == 0)
{
uint32_t v___x_10563_;
v___x_10563_ = 2;
v___y_10530_ = v___x_10563_;
goto v___jp_10529_;
}
else
{
goto v___jp_10542_;
}
}
else
{
goto v___jp_10542_;
}
}
else
{
goto v___jp_10523_;
}
}
else
{
goto v___jp_10523_;
}
}
}
else
{
uint64_t v___x_10564_; uint64_t v___x_10565_; uint64_t v___x_10566_; uint64_t v___x_10567_; uint64_t v___x_10568_;
v___x_10564_ = 3ULL;
v___x_10565_ = lean_uint32_to_uint64(v_selectedCount_10515_);
v___x_10566_ = 32ULL;
v___x_10567_ = lean_uint64_shift_left(v___x_10565_, v___x_10566_);
v___x_10568_ = lean_uint64_lor(v___x_10564_, v___x_10567_);
return v___x_10568_;
}
}
else
{
uint64_t v___x_10569_; uint64_t v___x_10570_; uint64_t v___x_10571_; uint64_t v___x_10572_; uint64_t v___x_10573_;
v___x_10569_ = 2ULL;
v___x_10570_ = lean_uint32_to_uint64(v_selectedCount_10515_);
v___x_10571_ = 32ULL;
v___x_10572_ = lean_uint64_shift_left(v___x_10570_, v___x_10571_);
v___x_10573_ = lean_uint64_lor(v___x_10569_, v___x_10572_);
return v___x_10573_;
}
}
else
{
goto v___jp_10517_;
}
}
else
{
goto v___jp_10517_;
}
}
else
{
goto v___jp_10517_;
}
v___jp_10517_:
{
uint64_t v___x_10518_; uint64_t v___x_10519_; uint64_t v___x_10520_; uint64_t v___x_10521_; uint64_t v___x_10522_;
v___x_10518_ = 1ULL;
v___x_10519_ = lean_uint32_to_uint64(v_selectedCount_10515_);
v___x_10520_ = 32ULL;
v___x_10521_ = lean_uint64_shift_left(v___x_10519_, v___x_10520_);
v___x_10522_ = lean_uint64_lor(v___x_10518_, v___x_10521_);
return v___x_10522_;
}
v___jp_10523_:
{
uint64_t v___x_10524_; uint64_t v___x_10525_; uint64_t v___x_10526_; uint64_t v___x_10527_; uint64_t v___x_10528_;
v___x_10524_ = 5ULL;
v___x_10525_ = lean_uint32_to_uint64(v_selectedCount_10515_);
v___x_10526_ = 32ULL;
v___x_10527_ = lean_uint64_shift_left(v___x_10525_, v___x_10526_);
v___x_10528_ = lean_uint64_lor(v___x_10524_, v___x_10527_);
return v___x_10528_;
}
v___jp_10529_:
{
uint32_t v___x_10531_; uint32_t v_nextCount_10532_; uint32_t v___x_10533_; uint32_t v___x_10534_; uint32_t v___x_10535_; uint32_t v_lo32_10536_; uint64_t v___x_10537_; uint64_t v___x_10538_; uint64_t v___x_10539_; uint64_t v___x_10540_; uint64_t v___x_10541_;
v___x_10531_ = 1;
v_nextCount_10532_ = lean_uint32_add(v_selectedCount_10515_, v___x_10531_);
v___x_10533_ = 256;
v___x_10534_ = 16;
v___x_10535_ = lean_uint32_shift_left(v___y_10530_, v___x_10534_);
v_lo32_10536_ = lean_uint32_lor(v___x_10533_, v___x_10535_);
v___x_10537_ = lean_uint32_to_uint64(v_lo32_10536_);
v___x_10538_ = lean_uint32_to_uint64(v_nextCount_10532_);
v___x_10539_ = 32ULL;
v___x_10540_ = lean_uint64_shift_left(v___x_10538_, v___x_10539_);
v___x_10541_ = lean_uint64_lor(v___x_10537_, v___x_10540_);
return v___x_10541_;
}
v___jp_10542_:
{
uint32_t v___x_10543_;
v___x_10543_ = 1;
v___y_10530_ = v___x_10543_;
goto v___jp_10529_;
}
}
}

LEAN_EXPORT uint32_t orb_worktree_decision_step(uint8_t v_opKind_10592_, uint8_t v_isOccupied_10593_, uint8_t v_isGitRepo_10594_, uint8_t v_branchCharsValid_10595_, uint8_t v_targetPathExists_10596_, uint8_t v_parentDirValid_10597_, uint32_t v_slugLen_10598_, uint32_t v_maxSlugLen_10599_, uint32_t v_activeWorktrees_10600_, uint32_t v_maxWorktrees_10601_){
_start:
{
uint8_t v___x_10602_; uint8_t v___x_10603_;
v___x_10602_ = 0;
v___x_10603_ = lean_uint8_dec_eq(v_opKind_10592_, v___x_10602_);
if (v___x_10603_ == 0)
{
uint8_t v___x_10604_; uint8_t v___x_10605_;
v___x_10604_ = 1;
v___x_10605_ = lean_uint8_dec_eq(v_opKind_10592_, v___x_10604_);
if (v___x_10605_ == 0)
{
uint32_t v___x_10606_;
v___x_10606_ = 7;
return v___x_10606_;
}
else
{
uint8_t v___x_10607_;
v___x_10607_ = lean_uint8_dec_eq(v_isGitRepo_10594_, v___x_10602_);
if (v___x_10607_ == 0)
{
uint8_t v___x_10608_;
v___x_10608_ = lean_uint8_dec_eq(v_parentDirValid_10597_, v___x_10602_);
if (v___x_10608_ == 0)
{
uint8_t v___x_10609_;
v___x_10609_ = lean_uint8_dec_eq(v_branchCharsValid_10595_, v___x_10602_);
if (v___x_10609_ == 0)
{
uint32_t v___x_10610_; uint8_t v___x_10611_;
v___x_10610_ = 0;
v___x_10611_ = lean_uint32_dec_eq(v_slugLen_10598_, v___x_10610_);
if (v___x_10611_ == 0)
{
uint8_t v___x_10612_;
v___x_10612_ = lean_uint32_dec_eq(v_maxSlugLen_10599_, v___x_10610_);
if (v___x_10612_ == 0)
{
uint8_t v___x_10613_;
v___x_10613_ = lean_uint32_dec_lt(v_maxSlugLen_10599_, v_slugLen_10598_);
if (v___x_10613_ == 0)
{
uint8_t v___x_10614_;
v___x_10614_ = lean_uint8_dec_eq(v_targetPathExists_10596_, v___x_10602_);
if (v___x_10614_ == 0)
{
uint32_t v___x_10615_;
v___x_10615_ = 5;
return v___x_10615_;
}
else
{
uint8_t v___x_10616_;
v___x_10616_ = lean_uint32_dec_eq(v_maxWorktrees_10601_, v___x_10610_);
if (v___x_10616_ == 0)
{
uint8_t v___x_10617_;
v___x_10617_ = lean_uint32_dec_le(v_maxWorktrees_10601_, v_activeWorktrees_10600_);
if (v___x_10617_ == 0)
{
uint32_t v___x_10618_;
v___x_10618_ = 257;
return v___x_10618_;
}
else
{
uint32_t v___x_10619_;
v___x_10619_ = 6;
return v___x_10619_;
}
}
else
{
uint32_t v___x_10620_;
v___x_10620_ = 6;
return v___x_10620_;
}
}
}
else
{
uint32_t v___x_10621_;
v___x_10621_ = 4;
return v___x_10621_;
}
}
else
{
uint32_t v___x_10622_;
v___x_10622_ = 4;
return v___x_10622_;
}
}
else
{
uint32_t v___x_10623_;
v___x_10623_ = 4;
return v___x_10623_;
}
}
else
{
uint32_t v___x_10624_;
v___x_10624_ = 4;
return v___x_10624_;
}
}
else
{
uint32_t v___x_10625_;
v___x_10625_ = 3;
return v___x_10625_;
}
}
else
{
uint32_t v___x_10626_;
v___x_10626_ = 2;
return v___x_10626_;
}
}
}
else
{
uint8_t v___x_10627_;
v___x_10627_ = lean_uint8_dec_eq(v_isOccupied_10593_, v___x_10602_);
if (v___x_10627_ == 0)
{
uint8_t v___x_10628_;
v___x_10628_ = lean_uint8_dec_eq(v_isGitRepo_10594_, v___x_10602_);
if (v___x_10628_ == 0)
{
uint8_t v___x_10629_;
v___x_10629_ = lean_uint8_dec_eq(v_parentDirValid_10597_, v___x_10602_);
if (v___x_10629_ == 0)
{
uint32_t v___x_10630_;
v___x_10630_ = 513;
return v___x_10630_;
}
else
{
uint32_t v___x_10631_;
v___x_10631_ = 1;
return v___x_10631_;
}
}
else
{
uint32_t v___x_10632_;
v___x_10632_ = 1;
return v___x_10632_;
}
}
else
{
uint32_t v___x_10633_;
v___x_10633_ = 256;
return v___x_10633_;
}
}
}
}

LEAN_EXPORT uint64_t orb_repo_diff_budget_step(uint8_t v_isGitRepo_10656_, uint8_t v_pathSafe_10657_, uint8_t v_hasUntracked_10658_, uint32_t v_modifiedCount_10659_, uint32_t v_stagedCount_10660_, uint32_t v_aheadCount_10661_, uint32_t v_behindCount_10662_, uint32_t v_diffBytes_10663_, uint32_t v_maxFiles_10664_, uint32_t v_maxBytes_10665_){
_start:
{
uint32_t v___y_10667_; uint32_t v___y_10668_; uint32_t v___y_10669_; uint32_t v___y_10670_; uint32_t v___y_10671_; uint32_t v___y_10685_; uint32_t v___y_10686_; uint32_t v___y_10687_; uint32_t v___y_10688_; uint8_t v___x_10690_; uint8_t v___x_10691_;
v___x_10690_ = 0;
v___x_10691_ = lean_uint8_dec_eq(v_isGitRepo_10656_, v___x_10690_);
if (v___x_10691_ == 0)
{
uint8_t v___x_10692_;
v___x_10692_ = lean_uint8_dec_eq(v_pathSafe_10657_, v___x_10690_);
if (v___x_10692_ == 0)
{
uint32_t v___x_10693_; uint32_t v___y_10695_; uint32_t v___y_10696_; uint32_t v___y_10697_; uint32_t v___y_10705_; uint32_t v___y_10706_; uint64_t v___y_10710_; uint32_t v___y_10711_; uint8_t v___x_10715_;
v___x_10693_ = 0;
v___x_10715_ = lean_uint32_dec_eq(v_maxFiles_10664_, v___x_10693_);
if (v___x_10715_ == 0)
{
uint8_t v___x_10716_;
v___x_10716_ = lean_uint32_dec_eq(v_maxBytes_10665_, v___x_10693_);
if (v___x_10716_ == 0)
{
uint64_t v___x_10717_; uint64_t v___x_10718_; uint64_t v___x_10719_; uint64_t v___y_10721_; uint8_t v___x_10726_;
v___x_10717_ = lean_uint32_to_uint64(v_modifiedCount_10659_);
v___x_10718_ = lean_uint32_to_uint64(v_stagedCount_10660_);
v___x_10719_ = lean_uint64_add(v___x_10717_, v___x_10718_);
v___x_10726_ = lean_uint8_dec_eq(v_hasUntracked_10658_, v___x_10690_);
if (v___x_10726_ == 0)
{
uint64_t v___x_10727_;
v___x_10727_ = 1ULL;
v___y_10721_ = v___x_10727_;
goto v___jp_10720_;
}
else
{
uint64_t v___x_10728_;
v___x_10728_ = 0ULL;
v___y_10721_ = v___x_10728_;
goto v___jp_10720_;
}
v___jp_10720_:
{
uint64_t v_totalChanges64_10722_; uint64_t v___x_10723_; uint8_t v___x_10724_;
v_totalChanges64_10722_ = lean_uint64_add(v___x_10719_, v___y_10721_);
v___x_10723_ = 0ULL;
v___x_10724_ = lean_uint64_dec_lt(v___x_10723_, v_totalChanges64_10722_);
if (v___x_10724_ == 0)
{
v___y_10710_ = v_totalChanges64_10722_;
v___y_10711_ = v___x_10693_;
goto v___jp_10709_;
}
else
{
uint32_t v___x_10725_;
v___x_10725_ = 512;
v___y_10710_ = v_totalChanges64_10722_;
v___y_10711_ = v___x_10725_;
goto v___jp_10709_;
}
}
}
else
{
uint64_t v___x_10729_;
v___x_10729_ = 3ULL;
return v___x_10729_;
}
}
else
{
uint64_t v___x_10730_;
v___x_10730_ = 3ULL;
return v___x_10730_;
}
v___jp_10694_:
{
uint8_t v___x_10698_;
v___x_10698_ = lean_uint32_dec_lt(v___x_10693_, v_aheadCount_10661_);
if (v___x_10698_ == 0)
{
uint8_t v___x_10699_;
v___x_10699_ = lean_uint32_dec_lt(v___x_10693_, v_behindCount_10662_);
if (v___x_10699_ == 0)
{
v___y_10685_ = v___y_10697_;
v___y_10686_ = v___y_10695_;
v___y_10687_ = v___y_10696_;
v___y_10688_ = v___x_10693_;
goto v___jp_10684_;
}
else
{
uint32_t v___x_10700_;
v___x_10700_ = 2;
v___y_10685_ = v___y_10697_;
v___y_10686_ = v___y_10695_;
v___y_10687_ = v___y_10696_;
v___y_10688_ = v___x_10700_;
goto v___jp_10684_;
}
}
else
{
uint8_t v___x_10701_;
v___x_10701_ = lean_uint32_dec_lt(v___x_10693_, v_behindCount_10662_);
if (v___x_10701_ == 0)
{
uint32_t v___x_10702_;
v___x_10702_ = 1;
v___y_10685_ = v___y_10697_;
v___y_10686_ = v___y_10695_;
v___y_10687_ = v___y_10696_;
v___y_10688_ = v___x_10702_;
goto v___jp_10684_;
}
else
{
uint32_t v___x_10703_;
v___x_10703_ = 3;
v___y_10685_ = v___y_10697_;
v___y_10686_ = v___y_10695_;
v___y_10687_ = v___y_10696_;
v___y_10688_ = v___x_10703_;
goto v___jp_10684_;
}
}
}
v___jp_10704_:
{
uint8_t v___x_10707_;
v___x_10707_ = lean_uint32_dec_lt(v_maxBytes_10665_, v_diffBytes_10663_);
if (v___x_10707_ == 0)
{
v___y_10695_ = v___y_10706_;
v___y_10696_ = v___y_10705_;
v___y_10697_ = v___x_10693_;
goto v___jp_10694_;
}
else
{
uint32_t v___x_10708_;
v___x_10708_ = 2048;
v___y_10695_ = v___y_10706_;
v___y_10696_ = v___y_10705_;
v___y_10697_ = v___x_10708_;
goto v___jp_10694_;
}
}
v___jp_10709_:
{
uint64_t v___x_10712_; uint8_t v___x_10713_;
v___x_10712_ = lean_uint32_to_uint64(v_maxFiles_10664_);
v___x_10713_ = lean_uint64_dec_lt(v___x_10712_, v___y_10710_);
if (v___x_10713_ == 0)
{
v___y_10705_ = v___y_10711_;
v___y_10706_ = v___x_10693_;
goto v___jp_10704_;
}
else
{
uint32_t v___x_10714_;
v___x_10714_ = 1024;
v___y_10705_ = v___y_10711_;
v___y_10706_ = v___x_10714_;
goto v___jp_10704_;
}
}
}
else
{
uint64_t v___x_10731_;
v___x_10731_ = 2ULL;
return v___x_10731_;
}
}
else
{
uint64_t v___x_10732_;
v___x_10732_ = 1ULL;
return v___x_10732_;
}
v___jp_10666_:
{
uint32_t v___x_10672_; uint32_t v___x_10673_; uint32_t v___x_10674_; uint32_t v___x_10675_; uint32_t v___x_10676_; uint32_t v___x_10677_; uint32_t v_lo32_10678_; uint64_t v___x_10679_; uint64_t v___x_10680_; uint64_t v___x_10681_; uint64_t v___x_10682_; uint64_t v___x_10683_;
v___x_10672_ = 256;
v___x_10673_ = lean_uint32_lor(v___x_10672_, v___y_10669_);
v___x_10674_ = lean_uint32_lor(v___x_10673_, v___y_10668_);
v___x_10675_ = lean_uint32_lor(v___x_10674_, v___y_10667_);
v___x_10676_ = 16;
v___x_10677_ = lean_uint32_shift_left(v___y_10670_, v___x_10676_);
v_lo32_10678_ = lean_uint32_lor(v___x_10675_, v___x_10677_);
v___x_10679_ = lean_uint32_to_uint64(v_lo32_10678_);
v___x_10680_ = lean_uint32_to_uint64(v___y_10671_);
v___x_10681_ = 32ULL;
v___x_10682_ = lean_uint64_shift_left(v___x_10680_, v___x_10681_);
v___x_10683_ = lean_uint64_lor(v___x_10679_, v___x_10682_);
return v___x_10683_;
}
v___jp_10684_:
{
uint8_t v___x_10689_;
v___x_10689_ = lean_uint32_dec_le(v_diffBytes_10663_, v_maxBytes_10665_);
if (v___x_10689_ == 0)
{
v___y_10667_ = v___y_10685_;
v___y_10668_ = v___y_10686_;
v___y_10669_ = v___y_10687_;
v___y_10670_ = v___y_10688_;
v___y_10671_ = v_maxBytes_10665_;
goto v___jp_10666_;
}
else
{
v___y_10667_ = v___y_10685_;
v___y_10668_ = v___y_10686_;
v___y_10669_ = v___y_10687_;
v___y_10670_ = v___y_10688_;
v___y_10671_ = v_diffBytes_10663_;
goto v___jp_10666_;
}
}
}
}

LEAN_EXPORT uint8_t orb_sidebar_move_target_admit(uint8_t v_itemKind_10755_, uint8_t v_dstIsSelfOrSubtree_10756_, uint32_t v_srcProjectOrd_10757_, uint32_t v_srcPathOrd_10758_, uint32_t v_srcParentOrd_10759_, uint32_t v_dstProjectOrd_10760_, uint32_t v_dstPathOrd_10761_){
_start:
{
uint8_t v___y_10763_; uint8_t v___y_10764_; uint8_t v___y_10765_; uint8_t v___y_10766_; uint8_t v___y_10771_; uint8_t v___y_10772_; uint8_t v___y_10773_; uint32_t v___y_10774_; uint8_t v___y_10778_; uint8_t v___x_10784_; uint8_t v___x_10785_;
v___x_10784_ = 3;
v___x_10785_ = lean_uint8_dec_le(v_itemKind_10755_, v___x_10784_);
if (v___x_10785_ == 0)
{
v___y_10778_ = v___x_10785_;
goto v___jp_10777_;
}
else
{
uint32_t v___x_10786_; uint8_t v___x_10787_;
v___x_10786_ = 0;
v___x_10787_ = lean_uint32_dec_eq(v_srcProjectOrd_10757_, v___x_10786_);
if (v___x_10787_ == 0)
{
uint8_t v___x_10788_;
v___x_10788_ = lean_uint32_dec_eq(v_dstProjectOrd_10760_, v___x_10786_);
if (v___x_10788_ == 0)
{
v___y_10778_ = v___x_10785_;
goto v___jp_10777_;
}
else
{
v___y_10778_ = v___x_10787_;
goto v___jp_10777_;
}
}
else
{
uint8_t v___x_10789_;
v___x_10789_ = 0;
v___y_10778_ = v___x_10789_;
goto v___jp_10777_;
}
}
v___jp_10762_:
{
if (v___y_10763_ == 0)
{
uint8_t v___x_10767_;
v___x_10767_ = 0;
return v___x_10767_;
}
else
{
if (v___y_10765_ == 0)
{
if (v___y_10766_ == 0)
{
return v___y_10764_;
}
else
{
uint8_t v___x_10768_;
v___x_10768_ = 0;
return v___x_10768_;
}
}
else
{
uint8_t v___x_10769_;
v___x_10769_ = 0;
return v___x_10769_;
}
}
}
v___jp_10770_:
{
uint8_t v___x_10775_;
v___x_10775_ = lean_uint32_dec_eq(v_srcProjectOrd_10757_, v_dstProjectOrd_10760_);
if (v___x_10775_ == 0)
{
v___y_10763_ = v___y_10771_;
v___y_10764_ = v___y_10772_;
v___y_10765_ = v___y_10773_;
v___y_10766_ = v___x_10775_;
goto v___jp_10762_;
}
else
{
uint8_t v___x_10776_;
v___x_10776_ = lean_uint32_dec_eq(v___y_10774_, v_dstPathOrd_10761_);
v___y_10763_ = v___y_10771_;
v___y_10764_ = v___y_10772_;
v___y_10765_ = v___y_10773_;
v___y_10766_ = v___x_10776_;
goto v___jp_10762_;
}
}
v___jp_10777_:
{
uint8_t v___x_10779_; uint8_t v___x_10780_;
v___x_10779_ = 1;
v___x_10780_ = lean_uint8_dec_eq(v_itemKind_10755_, v___x_10779_);
if (v___x_10780_ == 0)
{
uint8_t v___x_10781_; uint8_t v___x_10782_;
v___x_10781_ = 2;
v___x_10782_ = lean_uint8_dec_eq(v_itemKind_10755_, v___x_10781_);
if (v___x_10782_ == 0)
{
v___y_10771_ = v___y_10778_;
v___y_10772_ = v___x_10779_;
v___y_10773_ = v___x_10780_;
v___y_10774_ = v_srcPathOrd_10758_;
goto v___jp_10770_;
}
else
{
v___y_10771_ = v___y_10778_;
v___y_10772_ = v___x_10779_;
v___y_10773_ = v___x_10780_;
v___y_10774_ = v_srcParentOrd_10759_;
goto v___jp_10770_;
}
}
else
{
uint8_t v___x_10783_;
v___x_10783_ = lean_uint8_dec_eq(v_dstIsSelfOrSubtree_10756_, v___x_10779_);
v___y_10771_ = v___y_10778_;
v___y_10772_ = v___x_10779_;
v___y_10773_ = v___x_10783_;
v___y_10774_ = v_srcParentOrd_10759_;
goto v___jp_10770_;
}
}
}
}

LEAN_EXPORT uint64_t orb_sidebar_drag_step(uint8_t v_phase_10890_, uint8_t v_eventKind_10891_, uint8_t v_rowMovable_10892_, uint8_t v_targetCollapsed_10893_, uint8_t v_targetAdmitted_10894_, uint32_t v_distSq_10895_, uint32_t v_elapsedMs_10896_, uint32_t v_springElapsedMs_10897_, uint32_t v_hoverTargetOrd_10898_, uint32_t v_springTargetOrd_10899_, uint32_t v_edgeTopDistPx_10900_, uint32_t v_edgeBottomDistPx_10901_){
_start:
{
uint32_t v___y_10903_; uint32_t v___y_10904_; uint32_t v___y_10911_; uint32_t v___y_10916_; uint32_t v___y_10919_; uint8_t v___y_10920_; uint32_t v___y_10924_; uint32_t v___y_10927_; uint8_t v___y_10928_; uint8_t v___x_10930_; uint32_t v___y_10932_; uint8_t v___y_10933_; uint8_t v___y_10934_; uint8_t v___y_10935_; uint8_t v___y_10938_; uint32_t v___y_10939_; uint8_t v___y_10940_; uint32_t v___y_10944_; uint8_t v___y_10972_; uint32_t v___y_10973_; uint8_t v___y_10975_; uint8_t v___y_10978_; uint8_t v___y_10981_; uint8_t v___y_10982_; uint8_t v___y_10983_; uint32_t v___y_10984_; uint32_t v___y_10985_; uint8_t v___y_10996_; uint8_t v___y_10997_; uint8_t v___y_10998_; uint32_t v___y_10999_; uint8_t v___y_11002_; uint8_t v___y_11003_; uint8_t v___y_11004_; uint8_t v___y_11005_; uint32_t v___y_11006_; uint8_t v___y_11036_; uint8_t v___y_11037_; uint8_t v___y_11038_; uint8_t v___y_11039_; uint32_t v___y_11040_; uint8_t v___y_11044_; uint8_t v___y_11045_; uint8_t v___y_11046_; uint8_t v___y_11047_; uint32_t v___y_11048_; uint32_t v___y_11049_; uint8_t v___y_11053_; uint8_t v___y_11054_; uint8_t v___y_11055_; uint8_t v___y_11056_; uint32_t v___y_11057_; uint8_t v___y_11060_; uint8_t v___y_11061_; uint8_t v___y_11062_; uint8_t v___y_11088_; uint8_t v___y_11089_; uint8_t v___y_11090_; uint8_t v___y_11091_; uint8_t v___y_11092_; uint8_t v___y_11093_; uint8_t v___y_11096_; uint8_t v___y_11097_; uint8_t v___y_11098_; uint8_t v___y_11099_; uint8_t v___y_11100_; uint8_t v___y_11101_; uint8_t v___y_11106_; uint8_t v___y_11107_; uint8_t v___y_11108_; uint8_t v___y_11109_; uint8_t v___y_11110_; uint8_t v___y_11114_; uint8_t v___x_11116_;
v___x_10930_ = 3;
v___x_11116_ = lean_uint8_dec_lt(v___x_10930_, v_phase_10890_);
if (v___x_11116_ == 0)
{
uint8_t v___x_11117_; uint8_t v___x_11118_;
v___x_11117_ = 5;
v___x_11118_ = lean_uint8_dec_lt(v___x_11117_, v_eventKind_10891_);
if (v___x_11118_ == 0)
{
uint8_t v___x_11119_;
v___x_11119_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_11117_);
if (v___x_11119_ == 0)
{
uint8_t v___x_11120_; uint8_t v___x_11121_;
v___x_11120_ = 0;
v___x_11121_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_11120_);
if (v___x_11121_ == 0)
{
uint8_t v___x_11122_;
v___x_11122_ = lean_uint8_dec_eq(v_phase_10890_, v___x_11120_);
if (v___x_11122_ == 0)
{
uint8_t v___x_11123_; uint8_t v___x_11124_;
v___x_11123_ = 1;
v___x_11124_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_11123_);
if (v___x_11124_ == 0)
{
uint8_t v___x_11125_; uint8_t v___x_11126_;
v___x_11125_ = 2;
v___x_11126_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_11125_);
if (v___x_11126_ == 0)
{
uint8_t v___x_11127_;
v___x_11127_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_10930_);
if (v___x_11127_ == 0)
{
uint8_t v___x_11128_;
v___x_11128_ = lean_uint8_dec_eq(v_phase_10890_, v___x_11123_);
if (v___x_11128_ == 0)
{
uint8_t v___x_11129_;
v___x_11129_ = lean_uint8_dec_eq(v_phase_10890_, v___x_11125_);
if (v___x_11129_ == 0)
{
uint32_t v___x_11130_; uint8_t v___x_11131_;
v___x_11130_ = 0;
v___x_11131_ = lean_uint32_dec_eq(v_hoverTargetOrd_10898_, v___x_11130_);
if (v___x_11131_ == 0)
{
uint8_t v___x_11132_;
v___x_11132_ = lean_uint8_dec_eq(v_targetAdmitted_10894_, v___x_11123_);
if (v___x_11132_ == 0)
{
v___y_10975_ = v___x_11118_;
goto v___jp_10974_;
}
else
{
uint32_t v___x_11133_;
v___x_11133_ = 66560;
v___y_10944_ = v___x_11133_;
goto v___jp_10943_;
}
}
else
{
v___y_10975_ = v___x_11118_;
goto v___jp_10974_;
}
}
else
{
uint32_t v___x_11134_;
v___x_11134_ = 66816;
v___y_10944_ = v___x_11134_;
goto v___jp_10943_;
}
}
else
{
uint32_t v___x_11135_;
v___x_11135_ = 0;
v___y_10944_ = v___x_11135_;
goto v___jp_10943_;
}
}
else
{
uint8_t v___x_11136_;
v___x_11136_ = lean_uint8_dec_eq(v_phase_10890_, v___x_10930_);
if (v___x_11136_ == 0)
{
v___y_10978_ = v___x_11118_;
goto v___jp_10977_;
}
else
{
uint8_t v___x_11137_;
v___x_11137_ = lean_uint8_dec_eq(v_targetCollapsed_10893_, v___x_11123_);
if (v___x_11137_ == 0)
{
v___y_10978_ = v___x_11118_;
goto v___jp_10977_;
}
else
{
uint32_t v___x_11138_; uint8_t v___x_11139_;
v___x_11138_ = 0;
v___x_11139_ = lean_uint32_dec_eq(v_hoverTargetOrd_10898_, v___x_11138_);
if (v___x_11139_ == 0)
{
uint8_t v___x_11140_;
v___x_11140_ = lean_uint32_dec_eq(v_hoverTargetOrd_10898_, v_springTargetOrd_10899_);
if (v___x_11140_ == 0)
{
v___y_10978_ = v___x_11118_;
goto v___jp_10977_;
}
else
{
uint32_t v___x_11141_; uint8_t v___x_11142_;
v___x_11141_ = 450;
v___x_11142_ = lean_uint32_dec_le(v___x_11141_, v_springElapsedMs_10897_);
if (v___x_11142_ == 0)
{
v___y_10978_ = v___x_11118_;
goto v___jp_10977_;
}
else
{
uint32_t v___x_11143_;
v___x_11143_ = 771;
v___y_10944_ = v___x_11143_;
goto v___jp_10943_;
}
}
}
else
{
v___y_10978_ = v___x_11118_;
goto v___jp_10977_;
}
}
}
}
}
else
{
uint8_t v___x_11144_;
v___x_11144_ = lean_uint8_dec_eq(v_phase_10890_, v___x_11123_);
if (v___x_11144_ == 0)
{
uint8_t v___x_11145_;
v___x_11145_ = lean_uint8_dec_eq(v_phase_10890_, v___x_11125_);
if (v___x_11145_ == 0)
{
v___y_11096_ = v___x_11124_;
v___y_11097_ = v___x_11120_;
v___y_11098_ = v___x_11118_;
v___y_11099_ = v___x_11125_;
v___y_11100_ = v___x_11123_;
v___y_11101_ = v___x_11124_;
goto v___jp_11095_;
}
else
{
v___y_11106_ = v___x_11124_;
v___y_11107_ = v___x_11120_;
v___y_11108_ = v___x_11125_;
v___y_11109_ = v___x_11118_;
v___y_11110_ = v___x_11123_;
goto v___jp_11105_;
}
}
else
{
v___y_11106_ = v___x_11124_;
v___y_11107_ = v___x_11120_;
v___y_11108_ = v___x_11125_;
v___y_11109_ = v___x_11118_;
v___y_11110_ = v___x_11123_;
goto v___jp_11105_;
}
}
}
else
{
uint8_t v___x_11146_;
v___x_11146_ = lean_uint8_dec_eq(v_phase_10890_, v___x_11123_);
if (v___x_11146_ == 0)
{
v___y_11114_ = v___x_11118_;
goto v___jp_11113_;
}
else
{
uint32_t v___x_11147_; uint8_t v___x_11148_;
v___x_11147_ = 260;
v___x_11148_ = lean_uint32_dec_le(v___x_11147_, v_elapsedMs_10896_);
if (v___x_11148_ == 0)
{
v___y_11114_ = v___x_11118_;
goto v___jp_11113_;
}
else
{
uint32_t v___x_11149_; uint8_t v___x_11150_;
v___x_11149_ = 36;
v___x_11150_ = lean_uint32_dec_lt(v_distSq_10895_, v___x_11149_);
if (v___x_11150_ == 0)
{
v___y_11114_ = v___x_11118_;
goto v___jp_11113_;
}
else
{
uint32_t v___x_11151_;
v___x_11151_ = 258;
v___y_10944_ = v___x_11151_;
goto v___jp_10943_;
}
}
}
}
}
else
{
uint32_t v___x_11152_;
v___x_11152_ = 0;
v___y_10944_ = v___x_11152_;
goto v___jp_10943_;
}
}
else
{
uint8_t v___x_11153_; uint8_t v___x_11154_;
v___x_11153_ = 1;
v___x_11154_ = lean_uint8_dec_eq(v_rowMovable_10892_, v___x_11153_);
if (v___x_11154_ == 0)
{
uint32_t v___x_11155_;
v___x_11155_ = 0;
v___y_10944_ = v___x_11155_;
goto v___jp_10943_;
}
else
{
uint32_t v___x_11156_;
v___x_11156_ = 1;
v___y_10944_ = v___x_11156_;
goto v___jp_10943_;
}
}
}
else
{
uint8_t v___x_11157_; uint8_t v___x_11158_;
v___x_11157_ = 0;
v___x_11158_ = lean_uint8_dec_eq(v_phase_10890_, v___x_11157_);
if (v___x_11158_ == 0)
{
uint32_t v___x_11159_;
v___x_11159_ = 1536;
v___y_10944_ = v___x_11159_;
goto v___jp_10943_;
}
else
{
uint32_t v___x_11160_;
v___x_11160_ = 0;
v___y_10944_ = v___x_11160_;
goto v___jp_10943_;
}
}
}
else
{
goto v___jp_10913_;
}
}
else
{
goto v___jp_10913_;
}
v___jp_10902_:
{
uint64_t v___x_10905_; uint64_t v___x_10906_; uint64_t v___x_10907_; uint64_t v___x_10908_; uint64_t v___x_10909_;
v___x_10905_ = lean_uint32_to_uint64(v___y_10903_);
v___x_10906_ = lean_uint32_to_uint64(v___y_10904_);
v___x_10907_ = 32ULL;
v___x_10908_ = lean_uint64_shift_left(v___x_10906_, v___x_10907_);
v___x_10909_ = lean_uint64_lor(v___x_10905_, v___x_10908_);
return v___x_10909_;
}
v___jp_10910_:
{
uint32_t v___x_10912_;
v___x_10912_ = 0;
v___y_10903_ = v___y_10911_;
v___y_10904_ = v___x_10912_;
goto v___jp_10902_;
}
v___jp_10913_:
{
uint32_t v___x_10914_;
v___x_10914_ = 1536;
v___y_10911_ = v___x_10914_;
goto v___jp_10910_;
}
v___jp_10915_:
{
uint32_t v___x_10917_;
v___x_10917_ = 0;
v___y_10903_ = v___y_10916_;
v___y_10904_ = v___x_10917_;
goto v___jp_10902_;
}
v___jp_10918_:
{
if (v___y_10920_ == 0)
{
v___y_10916_ = v___y_10919_;
goto v___jp_10915_;
}
else
{
uint32_t v___x_10921_; uint8_t v___x_10922_;
v___x_10921_ = 0;
v___x_10922_ = lean_uint32_dec_eq(v_hoverTargetOrd_10898_, v___x_10921_);
if (v___x_10922_ == 0)
{
v___y_10903_ = v___y_10919_;
v___y_10904_ = v_hoverTargetOrd_10898_;
goto v___jp_10902_;
}
else
{
v___y_10916_ = v___y_10919_;
goto v___jp_10915_;
}
}
}
v___jp_10923_:
{
uint32_t v___x_10925_;
v___x_10925_ = 0;
v___y_10903_ = v___y_10924_;
v___y_10904_ = v___x_10925_;
goto v___jp_10902_;
}
v___jp_10926_:
{
uint8_t v___x_10929_;
v___x_10929_ = lean_uint8_dec_eq(v_targetCollapsed_10893_, v___y_10928_);
v___y_10919_ = v___y_10927_;
v___y_10920_ = v___x_10929_;
goto v___jp_10918_;
}
v___jp_10931_:
{
uint8_t v___x_10936_;
v___x_10936_ = lean_uint8_dec_eq(v_phase_10890_, v___x_10930_);
if (v___x_10936_ == 0)
{
if (v___y_10935_ == 0)
{
v___y_10919_ = v___y_10932_;
v___y_10920_ = v___y_10933_;
goto v___jp_10918_;
}
else
{
v___y_10927_ = v___y_10932_;
v___y_10928_ = v___y_10934_;
goto v___jp_10926_;
}
}
else
{
v___y_10927_ = v___y_10932_;
v___y_10928_ = v___y_10934_;
goto v___jp_10926_;
}
}
v___jp_10937_:
{
uint32_t v___x_10941_; uint8_t v___x_10942_;
v___x_10941_ = 36;
v___x_10942_ = lean_uint32_dec_le(v___x_10941_, v_distSq_10895_);
v___y_10932_ = v___y_10939_;
v___y_10933_ = v___y_10938_;
v___y_10934_ = v___y_10940_;
v___y_10935_ = v___x_10942_;
goto v___jp_10931_;
}
v___jp_10943_:
{
uint8_t v___x_10945_; uint8_t v___x_10946_;
v___x_10945_ = 5;
v___x_10946_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_10945_);
if (v___x_10946_ == 0)
{
uint8_t v___x_10947_; uint8_t v___x_10948_;
v___x_10947_ = 0;
v___x_10948_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_10947_);
if (v___x_10948_ == 0)
{
uint8_t v___x_10949_;
v___x_10949_ = lean_uint8_dec_eq(v_phase_10890_, v___x_10947_);
if (v___x_10949_ == 0)
{
uint8_t v___x_10950_; uint8_t v___x_10951_;
v___x_10950_ = 1;
v___x_10951_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_10950_);
if (v___x_10951_ == 0)
{
uint8_t v___x_10952_; uint8_t v___x_10953_;
v___x_10952_ = 2;
v___x_10953_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_10952_);
if (v___x_10953_ == 0)
{
uint8_t v___x_10954_;
v___x_10954_ = lean_uint8_dec_eq(v_eventKind_10891_, v___x_10930_);
if (v___x_10954_ == 0)
{
uint32_t v___x_10955_;
v___x_10955_ = 0;
v___y_10903_ = v___y_10944_;
v___y_10904_ = v___x_10955_;
goto v___jp_10902_;
}
else
{
uint8_t v___x_10956_;
v___x_10956_ = lean_uint8_dec_eq(v_phase_10890_, v___x_10930_);
if (v___x_10956_ == 0)
{
v___y_10924_ = v___y_10944_;
goto v___jp_10923_;
}
else
{
uint8_t v___x_10957_;
v___x_10957_ = lean_uint8_dec_eq(v_targetCollapsed_10893_, v___x_10950_);
if (v___x_10957_ == 0)
{
v___y_10924_ = v___y_10944_;
goto v___jp_10923_;
}
else
{
uint32_t v___x_10958_; uint8_t v___x_10959_;
v___x_10958_ = 0;
v___x_10959_ = lean_uint32_dec_eq(v_hoverTargetOrd_10898_, v___x_10958_);
if (v___x_10959_ == 0)
{
uint8_t v___x_10960_;
v___x_10960_ = lean_uint32_dec_eq(v_hoverTargetOrd_10898_, v_springTargetOrd_10899_);
if (v___x_10960_ == 0)
{
v___y_10924_ = v___y_10944_;
goto v___jp_10923_;
}
else
{
uint32_t v___x_10961_; uint8_t v___x_10962_;
v___x_10961_ = 450;
v___x_10962_ = lean_uint32_dec_le(v___x_10961_, v_springElapsedMs_10897_);
if (v___x_10962_ == 0)
{
v___y_10903_ = v___y_10944_;
v___y_10904_ = v_springTargetOrd_10899_;
goto v___jp_10902_;
}
else
{
v___y_10924_ = v___y_10944_;
goto v___jp_10923_;
}
}
}
else
{
v___y_10924_ = v___y_10944_;
goto v___jp_10923_;
}
}
}
}
}
else
{
uint8_t v___x_10963_;
v___x_10963_ = lean_uint8_dec_eq(v_phase_10890_, v___x_10950_);
if (v___x_10963_ == 0)
{
uint8_t v___x_10964_;
v___x_10964_ = lean_uint8_dec_eq(v_phase_10890_, v___x_10952_);
if (v___x_10964_ == 0)
{
v___y_10932_ = v___y_10944_;
v___y_10933_ = v___x_10951_;
v___y_10934_ = v___x_10950_;
v___y_10935_ = v___x_10951_;
goto v___jp_10931_;
}
else
{
v___y_10938_ = v___x_10951_;
v___y_10939_ = v___y_10944_;
v___y_10940_ = v___x_10950_;
goto v___jp_10937_;
}
}
else
{
v___y_10938_ = v___x_10951_;
v___y_10939_ = v___y_10944_;
v___y_10940_ = v___x_10950_;
goto v___jp_10937_;
}
}
}
else
{
uint8_t v___x_10965_;
v___x_10965_ = lean_uint8_dec_eq(v_phase_10890_, v___x_10950_);
if (v___x_10965_ == 0)
{
v___y_10903_ = v___y_10944_;
v___y_10904_ = v_springTargetOrd_10899_;
goto v___jp_10902_;
}
else
{
uint32_t v___x_10966_; uint8_t v___x_10967_;
v___x_10966_ = 260;
v___x_10967_ = lean_uint32_dec_le(v___x_10966_, v_elapsedMs_10896_);
if (v___x_10967_ == 0)
{
v___y_10903_ = v___y_10944_;
v___y_10904_ = v_springTargetOrd_10899_;
goto v___jp_10902_;
}
else
{
uint32_t v___x_10968_; uint8_t v___x_10969_;
v___x_10968_ = 36;
v___x_10969_ = lean_uint32_dec_lt(v_distSq_10895_, v___x_10968_);
if (v___x_10969_ == 0)
{
v___y_10903_ = v___y_10944_;
v___y_10904_ = v_springTargetOrd_10899_;
goto v___jp_10902_;
}
else
{
uint32_t v___x_10970_;
v___x_10970_ = 0;
v___y_10903_ = v___y_10944_;
v___y_10904_ = v___x_10970_;
goto v___jp_10902_;
}
}
}
}
}
else
{
v___y_10911_ = v___y_10944_;
goto v___jp_10910_;
}
}
else
{
v___y_10911_ = v___y_10944_;
goto v___jp_10910_;
}
}
else
{
v___y_10911_ = v___y_10944_;
goto v___jp_10910_;
}
}
v___jp_10971_:
{
if (v___y_10972_ == 0)
{
v___y_10944_ = v___y_10973_;
goto v___jp_10943_;
}
else
{
v___y_10911_ = v___y_10973_;
goto v___jp_10910_;
}
}
v___jp_10974_:
{
uint32_t v___x_10976_;
v___x_10976_ = 67072;
v___y_10972_ = v___y_10975_;
v___y_10973_ = v___x_10976_;
goto v___jp_10971_;
}
v___jp_10977_:
{
uint32_t v___x_10979_;
v___x_10979_ = lean_uint8_to_uint32(v_phase_10890_);
v___y_10972_ = v___y_10978_;
v___y_10973_ = v___x_10979_;
goto v___jp_10971_;
}
v___jp_10980_:
{
uint32_t v___x_10986_; uint32_t v___x_10987_; uint32_t v___x_10988_; uint32_t v___x_10989_; uint32_t v___x_10990_; uint32_t v___x_10991_; uint32_t v___x_10992_; uint32_t v___x_10993_; uint32_t v___x_10994_;
v___x_10986_ = lean_uint8_to_uint32(v___y_10982_);
v___x_10987_ = lean_uint8_to_uint32(v___y_10983_);
v___x_10988_ = 8;
v___x_10989_ = lean_uint32_shift_left(v___x_10987_, v___x_10988_);
v___x_10990_ = lean_uint32_lor(v___x_10986_, v___x_10989_);
v___x_10991_ = lean_uint32_lor(v___x_10990_, v___y_10985_);
v___x_10992_ = 24;
v___x_10993_ = lean_uint32_shift_left(v___y_10984_, v___x_10992_);
v___x_10994_ = lean_uint32_lor(v___x_10991_, v___x_10993_);
v___y_10972_ = v___y_10981_;
v___y_10973_ = v___x_10994_;
goto v___jp_10971_;
}
v___jp_10995_:
{
uint32_t v___x_11000_;
v___x_11000_ = 0;
v___y_10981_ = v___y_10997_;
v___y_10982_ = v___y_10996_;
v___y_10983_ = v___y_10998_;
v___y_10984_ = v___y_10999_;
v___y_10985_ = v___x_11000_;
goto v___jp_10980_;
}
v___jp_11001_:
{
if (v___y_11002_ == 0)
{
v___y_10996_ = v___y_11003_;
v___y_10997_ = v___y_11004_;
v___y_10998_ = v___y_11005_;
v___y_10999_ = v___y_11006_;
goto v___jp_10995_;
}
else
{
uint32_t v___x_11007_; uint8_t v___x_11008_;
v___x_11007_ = 36;
v___x_11008_ = lean_uint32_dec_lt(v_edgeTopDistPx_10900_, v___x_11007_);
if (v___x_11008_ == 0)
{
uint8_t v___x_11009_;
v___x_11009_ = lean_uint32_dec_lt(v_edgeBottomDistPx_10901_, v___x_11007_);
if (v___x_11009_ == 0)
{
uint32_t v___x_11010_;
v___x_11010_ = 0;
v___y_10981_ = v___y_11004_;
v___y_10982_ = v___y_11003_;
v___y_10983_ = v___y_11005_;
v___y_10984_ = v___y_11006_;
v___y_10985_ = v___x_11010_;
goto v___jp_10980_;
}
else
{
uint32_t v___x_11011_; uint32_t v___x_11012_; uint64_t v___x_11013_; uint64_t v___x_11014_; uint64_t v___x_11015_; uint64_t v___x_11016_; uint64_t v___x_11017_; uint64_t v___x_11018_; uint64_t v___x_11019_; uint32_t v___x_11020_; uint8_t v___x_11021_;
v___x_11011_ = 0;
v___x_11012_ = lean_uint32_sub(v___x_11007_, v_edgeBottomDistPx_10901_);
v___x_11013_ = lean_uint32_to_uint64(v___x_11012_);
v___x_11014_ = 10ULL;
v___x_11015_ = lean_uint64_mul(v___x_11013_, v___x_11014_);
v___x_11016_ = 35ULL;
v___x_11017_ = lean_uint64_add(v___x_11015_, v___x_11016_);
v___x_11018_ = 36ULL;
v___x_11019_ = lean_uint64_div(v___x_11017_, v___x_11018_);
v___x_11020_ = lean_uint64_to_uint32(v___x_11019_);
v___x_11021_ = lean_uint32_dec_lt(v___x_11011_, v___x_11020_);
if (v___x_11021_ == 0)
{
v___y_10981_ = v___y_11004_;
v___y_10982_ = v___y_11003_;
v___y_10983_ = v___y_11005_;
v___y_10984_ = v___y_11006_;
v___y_10985_ = v___x_11011_;
goto v___jp_10980_;
}
else
{
uint32_t v___x_11022_;
v___x_11022_ = 262144;
v___y_10981_ = v___y_11004_;
v___y_10982_ = v___y_11003_;
v___y_10983_ = v___y_11005_;
v___y_10984_ = v___y_11006_;
v___y_10985_ = v___x_11022_;
goto v___jp_10980_;
}
}
}
else
{
uint32_t v___x_11023_; uint32_t v___x_11024_; uint64_t v___x_11025_; uint64_t v___x_11026_; uint64_t v___x_11027_; uint64_t v___x_11028_; uint64_t v___x_11029_; uint64_t v___x_11030_; uint64_t v___x_11031_; uint32_t v___x_11032_; uint8_t v___x_11033_;
v___x_11023_ = 0;
v___x_11024_ = lean_uint32_sub(v___x_11007_, v_edgeTopDistPx_10900_);
v___x_11025_ = lean_uint32_to_uint64(v___x_11024_);
v___x_11026_ = 10ULL;
v___x_11027_ = lean_uint64_mul(v___x_11025_, v___x_11026_);
v___x_11028_ = 35ULL;
v___x_11029_ = lean_uint64_add(v___x_11027_, v___x_11028_);
v___x_11030_ = 36ULL;
v___x_11031_ = lean_uint64_div(v___x_11029_, v___x_11030_);
v___x_11032_ = lean_uint64_to_uint32(v___x_11031_);
v___x_11033_ = lean_uint32_dec_lt(v___x_11023_, v___x_11032_);
if (v___x_11033_ == 0)
{
v___y_10981_ = v___y_11004_;
v___y_10982_ = v___y_11003_;
v___y_10983_ = v___y_11005_;
v___y_10984_ = v___y_11006_;
v___y_10985_ = v___x_11023_;
goto v___jp_10980_;
}
else
{
uint32_t v___x_11034_;
v___x_11034_ = 131072;
v___y_10981_ = v___y_11004_;
v___y_10982_ = v___y_11003_;
v___y_10983_ = v___y_11005_;
v___y_10984_ = v___y_11006_;
v___y_10985_ = v___x_11034_;
goto v___jp_10980_;
}
}
}
}
v___jp_11035_:
{
uint32_t v___x_11041_; uint8_t v___x_11042_;
v___x_11041_ = 10;
v___x_11042_ = lean_uint32_dec_lt(v___x_11041_, v___y_11040_);
if (v___x_11042_ == 0)
{
v___y_11002_ = v___y_11036_;
v___y_11003_ = v___y_11038_;
v___y_11004_ = v___y_11037_;
v___y_11005_ = v___y_11039_;
v___y_11006_ = v___y_11040_;
goto v___jp_11001_;
}
else
{
v___y_11002_ = v___y_11036_;
v___y_11003_ = v___y_11038_;
v___y_11004_ = v___y_11037_;
v___y_11005_ = v___y_11039_;
v___y_11006_ = v___x_11041_;
goto v___jp_11001_;
}
}
v___jp_11043_:
{
uint32_t v___x_11050_; uint8_t v___x_11051_;
v___x_11050_ = 0;
v___x_11051_ = lean_uint32_dec_lt(v___x_11050_, v___y_11048_);
if (v___x_11051_ == 0)
{
v___y_11036_ = v___y_11044_;
v___y_11037_ = v___y_11046_;
v___y_11038_ = v___y_11045_;
v___y_11039_ = v___y_11047_;
v___y_11040_ = v___y_11049_;
goto v___jp_11035_;
}
else
{
v___y_11036_ = v___y_11044_;
v___y_11037_ = v___y_11046_;
v___y_11038_ = v___y_11045_;
v___y_11039_ = v___y_11047_;
v___y_11040_ = v___y_11048_;
goto v___jp_11035_;
}
}
v___jp_11052_:
{
uint32_t v___x_11058_;
v___x_11058_ = 0;
v___y_11044_ = v___y_11053_;
v___y_11045_ = v___y_11055_;
v___y_11046_ = v___y_11054_;
v___y_11047_ = v___y_11056_;
v___y_11048_ = v___y_11057_;
v___y_11049_ = v___x_11058_;
goto v___jp_11043_;
}
v___jp_11059_:
{
uint8_t v___x_11063_;
v___x_11063_ = lean_uint8_dec_eq(v___y_11061_, v___x_10930_);
if (v___x_11063_ == 0)
{
uint32_t v___x_11064_;
v___x_11064_ = 0;
v___y_10996_ = v___y_11061_;
v___y_10997_ = v___y_11060_;
v___y_10998_ = v___y_11062_;
v___y_10999_ = v___x_11064_;
goto v___jp_10995_;
}
else
{
uint32_t v___x_11065_; uint8_t v___x_11066_;
v___x_11065_ = 36;
v___x_11066_ = lean_uint32_dec_lt(v_edgeTopDistPx_10900_, v___x_11065_);
if (v___x_11066_ == 0)
{
uint32_t v___x_11067_; uint8_t v___x_11068_;
v___x_11067_ = 0;
v___x_11068_ = lean_uint32_dec_lt(v_edgeBottomDistPx_10901_, v___x_11065_);
if (v___x_11068_ == 0)
{
v___y_11053_ = v___x_11063_;
v___y_11054_ = v___y_11060_;
v___y_11055_ = v___y_11061_;
v___y_11056_ = v___y_11062_;
v___y_11057_ = v___x_11067_;
goto v___jp_11052_;
}
else
{
uint32_t v___x_11069_; uint64_t v___x_11070_; uint64_t v___x_11071_; uint64_t v___x_11072_; uint64_t v___x_11073_; uint64_t v___x_11074_; uint64_t v___x_11075_; uint64_t v___x_11076_; uint32_t v___x_11077_;
v___x_11069_ = lean_uint32_sub(v___x_11065_, v_edgeBottomDistPx_10901_);
v___x_11070_ = lean_uint32_to_uint64(v___x_11069_);
v___x_11071_ = 10ULL;
v___x_11072_ = lean_uint64_mul(v___x_11070_, v___x_11071_);
v___x_11073_ = 35ULL;
v___x_11074_ = lean_uint64_add(v___x_11072_, v___x_11073_);
v___x_11075_ = 36ULL;
v___x_11076_ = lean_uint64_div(v___x_11074_, v___x_11075_);
v___x_11077_ = lean_uint64_to_uint32(v___x_11076_);
v___y_11044_ = v___x_11063_;
v___y_11045_ = v___y_11061_;
v___y_11046_ = v___y_11060_;
v___y_11047_ = v___y_11062_;
v___y_11048_ = v___x_11067_;
v___y_11049_ = v___x_11077_;
goto v___jp_11043_;
}
}
else
{
uint32_t v___x_11078_; uint64_t v___x_11079_; uint64_t v___x_11080_; uint64_t v___x_11081_; uint64_t v___x_11082_; uint64_t v___x_11083_; uint64_t v___x_11084_; uint64_t v___x_11085_; uint32_t v___x_11086_;
v___x_11078_ = lean_uint32_sub(v___x_11065_, v_edgeTopDistPx_10900_);
v___x_11079_ = lean_uint32_to_uint64(v___x_11078_);
v___x_11080_ = 10ULL;
v___x_11081_ = lean_uint64_mul(v___x_11079_, v___x_11080_);
v___x_11082_ = 35ULL;
v___x_11083_ = lean_uint64_add(v___x_11081_, v___x_11082_);
v___x_11084_ = 36ULL;
v___x_11085_ = lean_uint64_div(v___x_11083_, v___x_11084_);
v___x_11086_ = lean_uint64_to_uint32(v___x_11085_);
v___y_11053_ = v___x_11063_;
v___y_11054_ = v___y_11060_;
v___y_11055_ = v___y_11061_;
v___y_11056_ = v___y_11062_;
v___y_11057_ = v___x_11086_;
goto v___jp_11052_;
}
}
}
v___jp_11087_:
{
uint8_t v___x_11094_;
v___x_11094_ = lean_uint8_dec_eq(v_phase_10890_, v___x_10930_);
if (v___x_11094_ == 0)
{
if (v___y_11089_ == 0)
{
if (v___y_11093_ == 0)
{
v___y_11060_ = v___y_11090_;
v___y_11061_ = v___y_11092_;
v___y_11062_ = v___y_11088_;
goto v___jp_11059_;
}
else
{
v___y_11060_ = v___y_11090_;
v___y_11061_ = v___y_11091_;
v___y_11062_ = v___y_11088_;
goto v___jp_11059_;
}
}
else
{
v___y_11060_ = v___y_11090_;
v___y_11061_ = v___x_10930_;
v___y_11062_ = v___y_11091_;
goto v___jp_11059_;
}
}
else
{
if (v___y_11089_ == 0)
{
v___y_11060_ = v___y_11090_;
v___y_11061_ = v___x_10930_;
v___y_11062_ = v___y_11088_;
goto v___jp_11059_;
}
else
{
v___y_11060_ = v___y_11090_;
v___y_11061_ = v___x_10930_;
v___y_11062_ = v___y_11091_;
goto v___jp_11059_;
}
}
}
v___jp_11095_:
{
uint8_t v___x_11102_;
v___x_11102_ = lean_uint8_dec_eq(v_phase_10890_, v___y_11099_);
if (v___x_11102_ == 0)
{
v___y_11088_ = v___y_11097_;
v___y_11089_ = v___y_11101_;
v___y_11090_ = v___y_11098_;
v___y_11091_ = v___y_11099_;
v___y_11092_ = v___y_11100_;
v___y_11093_ = v___y_11096_;
goto v___jp_11087_;
}
else
{
uint32_t v___x_11103_; uint8_t v___x_11104_;
v___x_11103_ = 36;
v___x_11104_ = lean_uint32_dec_lt(v_distSq_10895_, v___x_11103_);
v___y_11088_ = v___y_11097_;
v___y_11089_ = v___y_11101_;
v___y_11090_ = v___y_11098_;
v___y_11091_ = v___y_11099_;
v___y_11092_ = v___y_11100_;
v___y_11093_ = v___x_11104_;
goto v___jp_11087_;
}
}
v___jp_11105_:
{
uint32_t v___x_11111_; uint8_t v___x_11112_;
v___x_11111_ = 36;
v___x_11112_ = lean_uint32_dec_le(v___x_11111_, v_distSq_10895_);
v___y_11096_ = v___y_11106_;
v___y_11097_ = v___y_11107_;
v___y_11098_ = v___y_11109_;
v___y_11099_ = v___y_11108_;
v___y_11100_ = v___y_11110_;
v___y_11101_ = v___x_11112_;
goto v___jp_11095_;
}
v___jp_11113_:
{
uint32_t v___x_11115_;
v___x_11115_ = lean_uint8_to_uint32(v_phase_10890_);
v___y_10972_ = v___y_11114_;
v___y_10973_ = v___x_11115_;
goto v___jp_10971_;
}
}
}

LEAN_EXPORT uint64_t orb_followup_queue_step(uint8_t v_op_11187_, uint32_t v_serverRev_11188_, uint32_t v_incomingServerRev_11189_, uint32_t v_expectedServerRev_11190_, uint64_t v_clientMsgId_11191_, uint64_t v_trackedMsgId_11192_, uint64_t v_deliveredMsgId_11193_, uint64_t v_postedAfterSeq_11194_, uint64_t v_turnSeq_11195_, uint8_t v_optimisticSending_11196_, uint8_t v_serverListed_11197_, uint8_t v_contentMatched_11198_, uint8_t v_alreadyDelivered_11199_){
_start:
{
uint32_t v___y_11201_; uint32_t v___y_11202_; uint32_t v___y_11203_; uint32_t v___y_11204_; uint32_t v___y_11205_; uint8_t v___y_11215_; uint32_t v___y_11216_; uint32_t v___y_11217_; uint32_t v___y_11218_; uint32_t v___y_11219_; uint32_t v___y_11220_; uint32_t v___y_11223_; uint8_t v___y_11224_; uint32_t v___y_11225_; uint32_t v___y_11226_; uint8_t v___y_11227_; uint32_t v___y_11228_; uint8_t v___x_11234_; uint8_t v_opOk_11235_; uint8_t v___x_11236_; uint32_t v___y_11238_; uint8_t v___y_11239_; uint8_t v___y_11240_; uint8_t v___y_11241_; uint32_t v___y_11242_; uint8_t v___y_11243_; uint8_t v___y_11244_; uint8_t v___y_11245_; uint8_t v___y_11246_; uint8_t v___y_11258_; uint32_t v___y_11259_; uint8_t v___y_11260_; uint8_t v___y_11261_; uint32_t v___y_11262_; uint8_t v___y_11263_; uint8_t v___y_11264_; uint8_t v___y_11265_; uint8_t v___y_11266_; uint8_t v___y_11267_; uint8_t v___y_11268_; uint32_t v___y_11270_; uint8_t v___y_11271_; uint8_t v___y_11272_; uint32_t v___y_11273_; uint8_t v___y_11274_; uint8_t v___y_11275_; uint8_t v___y_11276_; uint8_t v___y_11277_; uint8_t v___y_11278_; uint8_t v___y_11279_; uint8_t v___y_11280_; uint8_t v___y_11281_; uint8_t v___y_11283_; uint8_t v___y_11284_; uint32_t v___y_11285_; uint8_t v___y_11286_; uint8_t v___y_11287_; uint8_t v___y_11288_; uint8_t v___y_11289_; uint8_t v___y_11290_; uint8_t v___y_11291_; uint8_t v___y_11292_; uint32_t v___y_11293_; uint8_t v___y_11296_; uint8_t v___y_11297_; uint32_t v___y_11298_; uint8_t v___y_11299_; uint8_t v___y_11300_; uint8_t v___y_11301_; uint8_t v___y_11302_; uint8_t v___y_11303_; uint8_t v___y_11304_; uint8_t v___y_11305_; uint8_t v___y_11306_; uint32_t v___y_11307_; uint8_t v___y_11309_; uint32_t v___y_11310_; uint8_t v___y_11311_; uint8_t v___y_11312_; uint8_t v___y_11313_; uint8_t v___y_11314_; uint8_t v___y_11315_; uint8_t v___y_11316_; uint8_t v___y_11317_; uint8_t v___y_11318_; uint8_t v___y_11319_; uint8_t v___y_11324_; uint8_t v___y_11325_; uint32_t v___y_11326_; uint8_t v___y_11327_; uint8_t v___y_11328_; uint8_t v___y_11329_; uint8_t v___y_11330_; uint8_t v___y_11331_; uint8_t v___y_11332_; uint8_t v___y_11333_; uint8_t v___y_11334_; uint32_t v___y_11335_; uint8_t v___y_11338_; uint32_t v___y_11339_; uint8_t v___y_11340_; uint8_t v___y_11341_; uint8_t v___y_11342_; uint8_t v___y_11343_; uint8_t v___y_11344_; uint8_t v___y_11345_; uint8_t v___y_11346_; uint8_t v___y_11347_; uint8_t v___y_11348_; uint8_t v___y_11350_; uint8_t v___y_11351_; uint32_t v___y_11352_; uint8_t v___y_11353_; uint8_t v___y_11354_; uint8_t v___y_11355_; uint8_t v___y_11356_; uint8_t v___y_11357_; uint8_t v___y_11358_; uint8_t v___y_11359_; uint8_t v___y_11360_; uint8_t v___y_11367_; uint32_t v___y_11368_; uint8_t v___y_11369_; uint8_t v___y_11370_; uint8_t v___y_11371_; uint8_t v___y_11372_; uint8_t v___y_11373_; uint8_t v___y_11374_; uint8_t v___y_11375_; uint8_t v___y_11380_; uint32_t v___y_11381_; uint8_t v___y_11382_; uint8_t v___y_11383_; uint8_t v___y_11384_; uint8_t v___y_11385_; uint8_t v___y_11386_; uint8_t v___y_11387_; uint8_t v___y_11388_; uint8_t v___y_11390_; uint32_t v___y_11391_; uint8_t v___y_11392_; uint8_t v___y_11393_; uint8_t v___y_11394_; uint8_t v___y_11395_; uint8_t v___y_11396_; uint8_t v___y_11397_; uint8_t v___y_11403_; uint8_t v___y_11404_; uint32_t v___y_11405_; uint8_t v___y_11406_; uint8_t v___y_11407_; uint8_t v___y_11408_; uint8_t v___y_11409_; uint8_t v___y_11410_; uint8_t v___y_11411_; uint64_t v___y_11414_; uint32_t v___y_11415_; uint8_t v___y_11416_; uint8_t v___y_11417_; uint8_t v___y_11418_; uint8_t v___y_11427_; uint8_t v___x_11432_;
v___x_11234_ = 3;
v_opOk_11235_ = lean_uint8_dec_le(v_op_11187_, v___x_11234_);
v___x_11236_ = 1;
v___x_11432_ = lean_uint8_dec_le(v_optimisticSending_11196_, v___x_11236_);
if (v___x_11432_ == 0)
{
v___y_11427_ = v___x_11432_;
goto v___jp_11426_;
}
else
{
uint8_t v___x_11433_;
v___x_11433_ = lean_uint8_dec_le(v_serverListed_11197_, v___x_11236_);
if (v___x_11433_ == 0)
{
v___y_11427_ = v___x_11433_;
goto v___jp_11426_;
}
else
{
uint8_t v___x_11434_;
v___x_11434_ = lean_uint8_dec_le(v_contentMatched_11198_, v___x_11236_);
if (v___x_11434_ == 0)
{
v___y_11427_ = v___x_11434_;
goto v___jp_11426_;
}
else
{
uint8_t v___x_11435_;
v___x_11435_ = lean_uint8_dec_le(v_alreadyDelivered_11199_, v___x_11236_);
v___y_11427_ = v___x_11435_;
goto v___jp_11426_;
}
}
}
v___jp_11200_:
{
uint32_t v___x_11206_; uint32_t v___x_11207_; uint32_t v_lo32_11208_; uint64_t v___x_11209_; uint64_t v___x_11210_; uint64_t v___x_11211_; uint64_t v___x_11212_; uint64_t v___x_11213_;
v___x_11206_ = lean_uint32_lor(v___y_11202_, v___y_11204_);
v___x_11207_ = lean_uint32_lor(v___x_11206_, v___y_11203_);
v_lo32_11208_ = lean_uint32_lor(v___x_11207_, v___y_11205_);
v___x_11209_ = lean_uint32_to_uint64(v_lo32_11208_);
v___x_11210_ = lean_uint32_to_uint64(v___y_11201_);
v___x_11211_ = 32ULL;
v___x_11212_ = lean_uint64_shift_left(v___x_11210_, v___x_11211_);
v___x_11213_ = lean_uint64_lor(v___x_11209_, v___x_11212_);
return v___x_11213_;
}
v___jp_11214_:
{
if (v___y_11215_ == 0)
{
v___y_11201_ = v___y_11216_;
v___y_11202_ = v___y_11217_;
v___y_11203_ = v___y_11220_;
v___y_11204_ = v___y_11219_;
v___y_11205_ = v___y_11218_;
goto v___jp_11200_;
}
else
{
uint32_t v___x_11221_;
v___x_11221_ = 1024;
v___y_11201_ = v___y_11216_;
v___y_11202_ = v___y_11217_;
v___y_11203_ = v___y_11220_;
v___y_11204_ = v___y_11219_;
v___y_11205_ = v___x_11221_;
goto v___jp_11200_;
}
}
v___jp_11222_:
{
if (v___y_11227_ == 0)
{
v___y_11215_ = v___y_11224_;
v___y_11216_ = v___y_11223_;
v___y_11217_ = v___y_11225_;
v___y_11218_ = v___y_11226_;
v___y_11219_ = v___y_11228_;
v___y_11220_ = v___y_11226_;
goto v___jp_11214_;
}
else
{
uint32_t v___x_11229_;
v___x_11229_ = 512;
v___y_11215_ = v___y_11224_;
v___y_11216_ = v___y_11223_;
v___y_11217_ = v___y_11225_;
v___y_11218_ = v___y_11226_;
v___y_11219_ = v___y_11228_;
v___y_11220_ = v___x_11229_;
goto v___jp_11214_;
}
}
v___jp_11230_:
{
uint64_t v___x_11231_; uint64_t v___x_11232_; uint64_t v___x_11233_;
v___x_11231_ = lean_uint32_to_uint64(v_serverRev_11188_);
v___x_11232_ = 32ULL;
v___x_11233_ = lean_uint64_shift_left(v___x_11231_, v___x_11232_);
return v___x_11233_;
}
v___jp_11237_:
{
if (v___y_11240_ == 0)
{
if (v___y_11243_ == 0)
{
uint8_t v___x_11247_;
v___x_11247_ = lean_uint8_dec_eq(v_op_11187_, v___x_11236_);
if (v___x_11247_ == 0)
{
if (v___y_11245_ == 0)
{
if (v___y_11241_ == 0)
{
uint32_t v___x_11248_;
v___x_11248_ = 4;
v___y_11223_ = v___y_11238_;
v___y_11224_ = v___y_11239_;
v___y_11225_ = v___x_11248_;
v___y_11226_ = v___y_11242_;
v___y_11227_ = v___y_11246_;
v___y_11228_ = v___y_11242_;
goto v___jp_11222_;
}
else
{
uint32_t v___x_11249_;
v___x_11249_ = 3;
v___y_11223_ = v___y_11238_;
v___y_11224_ = v___y_11239_;
v___y_11225_ = v___x_11249_;
v___y_11226_ = v___y_11242_;
v___y_11227_ = v___y_11246_;
v___y_11228_ = v___y_11242_;
goto v___jp_11222_;
}
}
else
{
if (v___y_11244_ == 0)
{
v___y_11223_ = v___y_11238_;
v___y_11224_ = v___y_11239_;
v___y_11225_ = v___y_11242_;
v___y_11226_ = v___y_11242_;
v___y_11227_ = v___y_11246_;
v___y_11228_ = v___y_11242_;
goto v___jp_11222_;
}
else
{
uint32_t v___x_11250_;
v___x_11250_ = 3;
v___y_11223_ = v___y_11238_;
v___y_11224_ = v___y_11239_;
v___y_11225_ = v___x_11250_;
v___y_11226_ = v___y_11242_;
v___y_11227_ = v___y_11246_;
v___y_11228_ = v___y_11242_;
goto v___jp_11222_;
}
}
}
else
{
uint8_t v___x_11251_;
v___x_11251_ = lean_uint32_dec_eq(v_expectedServerRev_11190_, v_serverRev_11188_);
if (v___x_11251_ == 0)
{
uint32_t v___x_11252_;
v___x_11252_ = 2;
v___y_11223_ = v___y_11238_;
v___y_11224_ = v___y_11239_;
v___y_11225_ = v___x_11252_;
v___y_11226_ = v___y_11242_;
v___y_11227_ = v___y_11246_;
v___y_11228_ = v___y_11242_;
goto v___jp_11222_;
}
else
{
uint32_t v___x_11253_;
v___x_11253_ = 5;
v___y_11223_ = v___y_11238_;
v___y_11224_ = v___y_11239_;
v___y_11225_ = v___x_11253_;
v___y_11226_ = v___y_11242_;
v___y_11227_ = v___y_11246_;
v___y_11228_ = v___y_11242_;
goto v___jp_11222_;
}
}
}
else
{
uint32_t v___x_11254_;
v___x_11254_ = 2;
v___y_11223_ = v___y_11238_;
v___y_11224_ = v___y_11239_;
v___y_11225_ = v___x_11254_;
v___y_11226_ = v___y_11242_;
v___y_11227_ = v___y_11246_;
v___y_11228_ = v___y_11242_;
goto v___jp_11222_;
}
}
else
{
uint32_t v___x_11255_; uint32_t v___x_11256_;
v___x_11255_ = 1;
v___x_11256_ = 256;
v___y_11223_ = v___y_11238_;
v___y_11224_ = v___y_11239_;
v___y_11225_ = v___x_11255_;
v___y_11226_ = v___y_11242_;
v___y_11227_ = v___y_11246_;
v___y_11228_ = v___x_11256_;
goto v___jp_11222_;
}
}
v___jp_11257_:
{
if (v___y_11268_ == 0)
{
if (v___y_11258_ == 0)
{
if (v___y_11265_ == 0)
{
v___y_11238_ = v___y_11259_;
v___y_11239_ = v___y_11258_;
v___y_11240_ = v___y_11260_;
v___y_11241_ = v___y_11268_;
v___y_11242_ = v___y_11262_;
v___y_11243_ = v___y_11264_;
v___y_11244_ = v___y_11266_;
v___y_11245_ = v___y_11267_;
v___y_11246_ = v___y_11263_;
goto v___jp_11237_;
}
else
{
v___y_11238_ = v___y_11259_;
v___y_11239_ = v___y_11258_;
v___y_11240_ = v___y_11260_;
v___y_11241_ = v___y_11268_;
v___y_11242_ = v___y_11262_;
v___y_11243_ = v___y_11264_;
v___y_11244_ = v___y_11266_;
v___y_11245_ = v___y_11267_;
v___y_11246_ = v___y_11261_;
goto v___jp_11237_;
}
}
else
{
v___y_11238_ = v___y_11259_;
v___y_11239_ = v___y_11258_;
v___y_11240_ = v___y_11260_;
v___y_11241_ = v___y_11268_;
v___y_11242_ = v___y_11262_;
v___y_11243_ = v___y_11264_;
v___y_11244_ = v___y_11266_;
v___y_11245_ = v___y_11267_;
v___y_11246_ = v___y_11263_;
goto v___jp_11237_;
}
}
else
{
v___y_11238_ = v___y_11259_;
v___y_11239_ = v___y_11258_;
v___y_11240_ = v___y_11260_;
v___y_11241_ = v___y_11268_;
v___y_11242_ = v___y_11262_;
v___y_11243_ = v___y_11264_;
v___y_11244_ = v___y_11266_;
v___y_11245_ = v___y_11267_;
v___y_11246_ = v___y_11263_;
goto v___jp_11237_;
}
}
v___jp_11269_:
{
if (v___y_11274_ == 0)
{
v___y_11258_ = v___y_11271_;
v___y_11259_ = v___y_11270_;
v___y_11260_ = v___y_11272_;
v___y_11261_ = v___y_11281_;
v___y_11262_ = v___y_11273_;
v___y_11263_ = v___y_11275_;
v___y_11264_ = v___y_11276_;
v___y_11265_ = v___y_11279_;
v___y_11266_ = v___y_11278_;
v___y_11267_ = v___y_11280_;
v___y_11268_ = v___y_11277_;
goto v___jp_11257_;
}
else
{
v___y_11258_ = v___y_11271_;
v___y_11259_ = v___y_11270_;
v___y_11260_ = v___y_11272_;
v___y_11261_ = v___y_11281_;
v___y_11262_ = v___y_11273_;
v___y_11263_ = v___y_11275_;
v___y_11264_ = v___y_11276_;
v___y_11265_ = v___y_11279_;
v___y_11266_ = v___y_11278_;
v___y_11267_ = v___y_11280_;
v___y_11268_ = v___y_11275_;
goto v___jp_11257_;
}
}
v___jp_11282_:
{
uint8_t v___x_11294_;
v___x_11294_ = lean_uint64_dec_eq(v_clientMsgId_11191_, v_trackedMsgId_11192_);
v___y_11270_ = v___y_11293_;
v___y_11271_ = v___y_11283_;
v___y_11272_ = v___y_11284_;
v___y_11273_ = v___y_11285_;
v___y_11274_ = v___y_11286_;
v___y_11275_ = v___y_11287_;
v___y_11276_ = v___y_11288_;
v___y_11277_ = v___y_11289_;
v___y_11278_ = v___y_11291_;
v___y_11279_ = v___y_11290_;
v___y_11280_ = v___y_11292_;
v___y_11281_ = v___x_11294_;
goto v___jp_11269_;
}
v___jp_11295_:
{
if (v___y_11306_ == 0)
{
v___y_11270_ = v___y_11307_;
v___y_11271_ = v___y_11296_;
v___y_11272_ = v___y_11297_;
v___y_11273_ = v___y_11298_;
v___y_11274_ = v___y_11299_;
v___y_11275_ = v___y_11300_;
v___y_11276_ = v___y_11301_;
v___y_11277_ = v___y_11302_;
v___y_11278_ = v___y_11305_;
v___y_11279_ = v___y_11304_;
v___y_11280_ = v___y_11306_;
v___y_11281_ = v___y_11303_;
goto v___jp_11269_;
}
else
{
if (v___y_11297_ == 0)
{
v___y_11283_ = v___y_11296_;
v___y_11284_ = v___y_11297_;
v___y_11285_ = v___y_11298_;
v___y_11286_ = v___y_11299_;
v___y_11287_ = v___y_11300_;
v___y_11288_ = v___y_11301_;
v___y_11289_ = v___y_11302_;
v___y_11290_ = v___y_11304_;
v___y_11291_ = v___y_11305_;
v___y_11292_ = v___y_11306_;
v___y_11293_ = v___y_11307_;
goto v___jp_11282_;
}
else
{
v___y_11270_ = v___y_11307_;
v___y_11271_ = v___y_11296_;
v___y_11272_ = v___y_11297_;
v___y_11273_ = v___y_11298_;
v___y_11274_ = v___y_11299_;
v___y_11275_ = v___y_11300_;
v___y_11276_ = v___y_11301_;
v___y_11277_ = v___y_11302_;
v___y_11278_ = v___y_11305_;
v___y_11279_ = v___y_11304_;
v___y_11280_ = v___y_11306_;
v___y_11281_ = v___y_11302_;
goto v___jp_11269_;
}
}
}
v___jp_11308_:
{
uint8_t v___x_11320_;
v___x_11320_ = lean_uint8_dec_eq(v_op_11187_, v___x_11236_);
if (v___x_11320_ == 0)
{
v___y_11296_ = v___y_11309_;
v___y_11297_ = v___y_11319_;
v___y_11298_ = v___y_11310_;
v___y_11299_ = v___y_11311_;
v___y_11300_ = v___y_11312_;
v___y_11301_ = v___y_11313_;
v___y_11302_ = v___y_11314_;
v___y_11303_ = v___y_11315_;
v___y_11304_ = v___y_11317_;
v___y_11305_ = v___y_11316_;
v___y_11306_ = v___y_11318_;
v___y_11307_ = v_serverRev_11188_;
goto v___jp_11295_;
}
else
{
uint32_t v___x_11321_; uint32_t v___x_11322_;
v___x_11321_ = 1;
v___x_11322_ = lean_uint32_add(v_serverRev_11188_, v___x_11321_);
v___y_11296_ = v___y_11309_;
v___y_11297_ = v___y_11319_;
v___y_11298_ = v___y_11310_;
v___y_11299_ = v___y_11311_;
v___y_11300_ = v___y_11312_;
v___y_11301_ = v___y_11313_;
v___y_11302_ = v___y_11314_;
v___y_11303_ = v___y_11315_;
v___y_11304_ = v___y_11317_;
v___y_11305_ = v___y_11316_;
v___y_11306_ = v___y_11318_;
v___y_11307_ = v___x_11322_;
goto v___jp_11295_;
}
}
v___jp_11323_:
{
uint8_t v___x_11336_;
v___x_11336_ = lean_uint32_dec_lt(v_incomingServerRev_11189_, v_serverRev_11188_);
if (v___x_11336_ == 0)
{
v___y_11270_ = v___y_11335_;
v___y_11271_ = v___y_11324_;
v___y_11272_ = v___y_11325_;
v___y_11273_ = v___y_11326_;
v___y_11274_ = v___y_11327_;
v___y_11275_ = v___y_11328_;
v___y_11276_ = v___y_11329_;
v___y_11277_ = v___y_11330_;
v___y_11278_ = v___y_11333_;
v___y_11279_ = v___y_11332_;
v___y_11280_ = v___y_11334_;
v___y_11281_ = v___y_11331_;
goto v___jp_11269_;
}
else
{
v___y_11270_ = v___y_11335_;
v___y_11271_ = v___y_11324_;
v___y_11272_ = v___y_11325_;
v___y_11273_ = v___y_11326_;
v___y_11274_ = v___y_11327_;
v___y_11275_ = v___y_11328_;
v___y_11276_ = v___y_11329_;
v___y_11277_ = v___y_11330_;
v___y_11278_ = v___y_11333_;
v___y_11279_ = v___y_11332_;
v___y_11280_ = v___y_11334_;
v___y_11281_ = v___y_11330_;
goto v___jp_11269_;
}
}
v___jp_11337_:
{
if (v___y_11348_ == 0)
{
if (v___y_11342_ == 0)
{
v___y_11296_ = v___y_11338_;
v___y_11297_ = v___y_11348_;
v___y_11298_ = v___y_11339_;
v___y_11299_ = v___y_11340_;
v___y_11300_ = v___y_11341_;
v___y_11301_ = v___y_11342_;
v___y_11302_ = v___y_11343_;
v___y_11303_ = v___y_11344_;
v___y_11304_ = v___y_11346_;
v___y_11305_ = v___y_11345_;
v___y_11306_ = v___y_11347_;
v___y_11307_ = v_serverRev_11188_;
goto v___jp_11295_;
}
else
{
v___y_11324_ = v___y_11338_;
v___y_11325_ = v___y_11348_;
v___y_11326_ = v___y_11339_;
v___y_11327_ = v___y_11340_;
v___y_11328_ = v___y_11341_;
v___y_11329_ = v___y_11342_;
v___y_11330_ = v___y_11343_;
v___y_11331_ = v___y_11344_;
v___y_11332_ = v___y_11346_;
v___y_11333_ = v___y_11345_;
v___y_11334_ = v___y_11347_;
v___y_11335_ = v_serverRev_11188_;
goto v___jp_11323_;
}
}
else
{
if (v___y_11342_ == 0)
{
v___y_11309_ = v___y_11338_;
v___y_11310_ = v___y_11339_;
v___y_11311_ = v___y_11340_;
v___y_11312_ = v___y_11341_;
v___y_11313_ = v___y_11342_;
v___y_11314_ = v___y_11343_;
v___y_11315_ = v___y_11344_;
v___y_11316_ = v___y_11345_;
v___y_11317_ = v___y_11346_;
v___y_11318_ = v___y_11347_;
v___y_11319_ = v___y_11348_;
goto v___jp_11308_;
}
else
{
v___y_11324_ = v___y_11338_;
v___y_11325_ = v___y_11348_;
v___y_11326_ = v___y_11339_;
v___y_11327_ = v___y_11340_;
v___y_11328_ = v___y_11341_;
v___y_11329_ = v___y_11342_;
v___y_11330_ = v___y_11343_;
v___y_11331_ = v___y_11344_;
v___y_11332_ = v___y_11346_;
v___y_11333_ = v___y_11345_;
v___y_11334_ = v___y_11347_;
v___y_11335_ = v_incomingServerRev_11189_;
goto v___jp_11323_;
}
}
}
v___jp_11349_:
{
if (v___y_11355_ == 0)
{
uint8_t v___x_11361_;
v___x_11361_ = lean_uint8_dec_eq(v_op_11187_, v___x_11236_);
if (v___x_11361_ == 0)
{
if (v___y_11359_ == 0)
{
v___y_11338_ = v___y_11351_;
v___y_11339_ = v___y_11352_;
v___y_11340_ = v___y_11353_;
v___y_11341_ = v___y_11354_;
v___y_11342_ = v___y_11355_;
v___y_11343_ = v___y_11356_;
v___y_11344_ = v___y_11357_;
v___y_11345_ = v___y_11360_;
v___y_11346_ = v___y_11358_;
v___y_11347_ = v___y_11359_;
v___y_11348_ = v___y_11350_;
goto v___jp_11337_;
}
else
{
if (v___y_11358_ == 0)
{
v___y_11283_ = v___y_11351_;
v___y_11284_ = v___y_11358_;
v___y_11285_ = v___y_11352_;
v___y_11286_ = v___y_11353_;
v___y_11287_ = v___y_11354_;
v___y_11288_ = v___y_11355_;
v___y_11289_ = v___y_11356_;
v___y_11290_ = v___y_11358_;
v___y_11291_ = v___y_11360_;
v___y_11292_ = v___y_11359_;
v___y_11293_ = v_serverRev_11188_;
goto v___jp_11282_;
}
else
{
if (v___y_11360_ == 0)
{
v___y_11309_ = v___y_11351_;
v___y_11310_ = v___y_11352_;
v___y_11311_ = v___y_11353_;
v___y_11312_ = v___y_11354_;
v___y_11313_ = v___y_11355_;
v___y_11314_ = v___y_11356_;
v___y_11315_ = v___y_11357_;
v___y_11316_ = v___y_11360_;
v___y_11317_ = v___y_11358_;
v___y_11318_ = v___y_11359_;
v___y_11319_ = v___y_11359_;
goto v___jp_11308_;
}
else
{
v___y_11283_ = v___y_11351_;
v___y_11284_ = v___x_11361_;
v___y_11285_ = v___y_11352_;
v___y_11286_ = v___y_11353_;
v___y_11287_ = v___y_11354_;
v___y_11288_ = v___y_11355_;
v___y_11289_ = v___y_11356_;
v___y_11290_ = v___y_11358_;
v___y_11291_ = v___y_11360_;
v___y_11292_ = v___y_11359_;
v___y_11293_ = v_serverRev_11188_;
goto v___jp_11282_;
}
}
}
}
else
{
uint8_t v___x_11362_;
v___x_11362_ = lean_uint32_dec_eq(v_expectedServerRev_11190_, v_serverRev_11188_);
if (v___x_11362_ == 0)
{
v___y_11296_ = v___y_11351_;
v___y_11297_ = v___x_11362_;
v___y_11298_ = v___y_11352_;
v___y_11299_ = v___y_11353_;
v___y_11300_ = v___y_11354_;
v___y_11301_ = v___y_11355_;
v___y_11302_ = v___y_11356_;
v___y_11303_ = v___y_11357_;
v___y_11304_ = v___y_11358_;
v___y_11305_ = v___y_11360_;
v___y_11306_ = v___y_11359_;
v___y_11307_ = v_serverRev_11188_;
goto v___jp_11295_;
}
else
{
uint32_t v___x_11363_; uint8_t v___x_11364_;
v___x_11363_ = 4294967295;
v___x_11364_ = lean_uint32_dec_lt(v_serverRev_11188_, v___x_11363_);
v___y_11338_ = v___y_11351_;
v___y_11339_ = v___y_11352_;
v___y_11340_ = v___y_11353_;
v___y_11341_ = v___y_11354_;
v___y_11342_ = v___y_11355_;
v___y_11343_ = v___y_11356_;
v___y_11344_ = v___y_11357_;
v___y_11345_ = v___y_11360_;
v___y_11346_ = v___y_11358_;
v___y_11347_ = v___y_11359_;
v___y_11348_ = v___x_11364_;
goto v___jp_11337_;
}
}
}
else
{
uint8_t v___x_11365_;
v___x_11365_ = lean_uint32_dec_le(v_serverRev_11188_, v_incomingServerRev_11189_);
v___y_11338_ = v___y_11351_;
v___y_11339_ = v___y_11352_;
v___y_11340_ = v___y_11353_;
v___y_11341_ = v___y_11354_;
v___y_11342_ = v___y_11355_;
v___y_11343_ = v___y_11356_;
v___y_11344_ = v___y_11357_;
v___y_11345_ = v___y_11360_;
v___y_11346_ = v___y_11358_;
v___y_11347_ = v___y_11359_;
v___y_11348_ = v___x_11365_;
goto v___jp_11337_;
}
}
v___jp_11366_:
{
uint8_t v___x_11376_; uint8_t v___x_11377_;
v___x_11376_ = 2;
v___x_11377_ = lean_uint8_dec_eq(v_op_11187_, v___x_11376_);
if (v___x_11377_ == 0)
{
v___y_11350_ = v___y_11367_;
v___y_11351_ = v___y_11375_;
v___y_11352_ = v___y_11368_;
v___y_11353_ = v___y_11369_;
v___y_11354_ = v___y_11370_;
v___y_11355_ = v___y_11371_;
v___y_11356_ = v___y_11372_;
v___y_11357_ = v___y_11373_;
v___y_11358_ = v___y_11374_;
v___y_11359_ = v___x_11377_;
v___y_11360_ = v___x_11377_;
goto v___jp_11349_;
}
else
{
if (v___y_11374_ == 0)
{
v___y_11350_ = v___y_11367_;
v___y_11351_ = v___y_11375_;
v___y_11352_ = v___y_11368_;
v___y_11353_ = v___y_11369_;
v___y_11354_ = v___y_11370_;
v___y_11355_ = v___y_11371_;
v___y_11356_ = v___y_11372_;
v___y_11357_ = v___y_11373_;
v___y_11358_ = v___y_11374_;
v___y_11359_ = v___x_11377_;
v___y_11360_ = v___y_11374_;
goto v___jp_11349_;
}
else
{
uint8_t v___x_11378_;
v___x_11378_ = lean_uint64_dec_eq(v_clientMsgId_11191_, v_trackedMsgId_11192_);
if (v___x_11378_ == 0)
{
if (v___y_11369_ == 0)
{
v___y_11350_ = v___y_11367_;
v___y_11351_ = v___y_11375_;
v___y_11352_ = v___y_11368_;
v___y_11353_ = v___y_11369_;
v___y_11354_ = v___y_11370_;
v___y_11355_ = v___y_11371_;
v___y_11356_ = v___y_11372_;
v___y_11357_ = v___y_11373_;
v___y_11358_ = v___y_11374_;
v___y_11359_ = v___x_11377_;
v___y_11360_ = v___y_11374_;
goto v___jp_11349_;
}
else
{
v___y_11350_ = v___y_11367_;
v___y_11351_ = v___y_11375_;
v___y_11352_ = v___y_11368_;
v___y_11353_ = v___y_11369_;
v___y_11354_ = v___y_11370_;
v___y_11355_ = v___y_11371_;
v___y_11356_ = v___y_11372_;
v___y_11357_ = v___y_11373_;
v___y_11358_ = v___y_11374_;
v___y_11359_ = v___x_11377_;
v___y_11360_ = v___y_11370_;
goto v___jp_11349_;
}
}
else
{
v___y_11350_ = v___y_11367_;
v___y_11351_ = v___y_11375_;
v___y_11352_ = v___y_11368_;
v___y_11353_ = v___y_11369_;
v___y_11354_ = v___y_11370_;
v___y_11355_ = v___y_11371_;
v___y_11356_ = v___y_11372_;
v___y_11357_ = v___y_11373_;
v___y_11358_ = v___y_11374_;
v___y_11359_ = v___x_11377_;
v___y_11360_ = v___y_11372_;
goto v___jp_11349_;
}
}
}
}
v___jp_11379_:
{
if (v___y_11380_ == 0)
{
v___y_11367_ = v___y_11380_;
v___y_11368_ = v___y_11381_;
v___y_11369_ = v___y_11382_;
v___y_11370_ = v___y_11383_;
v___y_11371_ = v___y_11384_;
v___y_11372_ = v___y_11385_;
v___y_11373_ = v___y_11386_;
v___y_11374_ = v___y_11387_;
v___y_11375_ = v___y_11388_;
goto v___jp_11366_;
}
else
{
v___y_11367_ = v___y_11380_;
v___y_11368_ = v___y_11381_;
v___y_11369_ = v___y_11382_;
v___y_11370_ = v___y_11383_;
v___y_11371_ = v___y_11384_;
v___y_11372_ = v___y_11385_;
v___y_11373_ = v___y_11386_;
v___y_11374_ = v___y_11387_;
v___y_11375_ = v___y_11385_;
goto v___jp_11366_;
}
}
v___jp_11389_:
{
uint8_t v___x_11398_;
v___x_11398_ = lean_uint8_dec_eq(v_op_11187_, v___y_11390_);
if (v___x_11398_ == 0)
{
v___y_11380_ = v___y_11397_;
v___y_11381_ = v___y_11391_;
v___y_11382_ = v___y_11392_;
v___y_11383_ = v___y_11393_;
v___y_11384_ = v___x_11398_;
v___y_11385_ = v___y_11394_;
v___y_11386_ = v___y_11395_;
v___y_11387_ = v___y_11396_;
v___y_11388_ = v___x_11398_;
goto v___jp_11379_;
}
else
{
uint8_t v___x_11399_;
v___x_11399_ = lean_uint32_dec_le(v_serverRev_11188_, v_incomingServerRev_11189_);
if (v___x_11399_ == 0)
{
v___y_11380_ = v___y_11397_;
v___y_11381_ = v___y_11391_;
v___y_11382_ = v___y_11392_;
v___y_11383_ = v___y_11393_;
v___y_11384_ = v___x_11398_;
v___y_11385_ = v___y_11394_;
v___y_11386_ = v___y_11395_;
v___y_11387_ = v___y_11396_;
v___y_11388_ = v___x_11399_;
goto v___jp_11379_;
}
else
{
if (v___y_11396_ == 0)
{
v___y_11380_ = v___y_11397_;
v___y_11381_ = v___y_11391_;
v___y_11382_ = v___y_11392_;
v___y_11383_ = v___y_11393_;
v___y_11384_ = v___x_11398_;
v___y_11385_ = v___y_11394_;
v___y_11386_ = v___y_11395_;
v___y_11387_ = v___y_11396_;
v___y_11388_ = v___y_11396_;
goto v___jp_11379_;
}
else
{
if (v___y_11392_ == 0)
{
v___y_11380_ = v___y_11397_;
v___y_11381_ = v___y_11391_;
v___y_11382_ = v___y_11392_;
v___y_11383_ = v___y_11393_;
v___y_11384_ = v___x_11398_;
v___y_11385_ = v___y_11394_;
v___y_11386_ = v___y_11395_;
v___y_11387_ = v___y_11396_;
v___y_11388_ = v___y_11392_;
goto v___jp_11379_;
}
else
{
if (v___y_11395_ == 0)
{
v___y_11380_ = v___y_11397_;
v___y_11381_ = v___y_11391_;
v___y_11382_ = v___y_11392_;
v___y_11383_ = v___y_11393_;
v___y_11384_ = v___x_11398_;
v___y_11385_ = v___y_11394_;
v___y_11386_ = v___y_11395_;
v___y_11387_ = v___y_11396_;
v___y_11388_ = v___y_11395_;
goto v___jp_11379_;
}
else
{
uint8_t v___x_11400_;
v___x_11400_ = lean_uint8_dec_eq(v_optimisticSending_11196_, v___y_11390_);
if (v___x_11400_ == 0)
{
v___y_11380_ = v___y_11397_;
v___y_11381_ = v___y_11391_;
v___y_11382_ = v___y_11392_;
v___y_11383_ = v___y_11393_;
v___y_11384_ = v___x_11398_;
v___y_11385_ = v___y_11394_;
v___y_11386_ = v___y_11395_;
v___y_11387_ = v___y_11396_;
v___y_11388_ = v___x_11400_;
goto v___jp_11379_;
}
else
{
uint8_t v___x_11401_;
v___x_11401_ = lean_uint64_dec_lt(v_postedAfterSeq_11194_, v_turnSeq_11195_);
v___y_11380_ = v___y_11397_;
v___y_11381_ = v___y_11391_;
v___y_11382_ = v___y_11392_;
v___y_11383_ = v___y_11393_;
v___y_11384_ = v___x_11398_;
v___y_11385_ = v___y_11394_;
v___y_11386_ = v___y_11395_;
v___y_11387_ = v___y_11396_;
v___y_11388_ = v___x_11401_;
goto v___jp_11379_;
}
}
}
}
}
}
}
v___jp_11402_:
{
uint8_t v___x_11412_;
v___x_11412_ = lean_uint8_dec_eq(v_op_11187_, v___x_11234_);
if (v___x_11412_ == 0)
{
v___y_11390_ = v___y_11403_;
v___y_11391_ = v___y_11405_;
v___y_11392_ = v___y_11406_;
v___y_11393_ = v___y_11407_;
v___y_11394_ = v___y_11408_;
v___y_11395_ = v___y_11409_;
v___y_11396_ = v___y_11410_;
v___y_11397_ = v___x_11412_;
goto v___jp_11389_;
}
else
{
if (v___y_11404_ == 0)
{
v___y_11390_ = v___y_11403_;
v___y_11391_ = v___y_11405_;
v___y_11392_ = v___y_11406_;
v___y_11393_ = v___y_11407_;
v___y_11394_ = v___y_11408_;
v___y_11395_ = v___y_11409_;
v___y_11396_ = v___y_11410_;
v___y_11397_ = v___y_11411_;
goto v___jp_11389_;
}
else
{
v___y_11390_ = v___y_11403_;
v___y_11391_ = v___y_11405_;
v___y_11392_ = v___y_11406_;
v___y_11393_ = v___y_11407_;
v___y_11394_ = v___y_11408_;
v___y_11395_ = v___y_11409_;
v___y_11396_ = v___y_11410_;
v___y_11397_ = v___y_11408_;
goto v___jp_11389_;
}
}
}
v___jp_11413_:
{
uint8_t v___x_11419_; uint8_t v_notDelivered_11420_; uint8_t v_serverUnlisted_11421_;
v___x_11419_ = 0;
v_notDelivered_11420_ = lean_uint8_dec_eq(v_alreadyDelivered_11199_, v___x_11419_);
v_serverUnlisted_11421_ = lean_uint8_dec_eq(v_serverListed_11197_, v___x_11419_);
if (v___y_11418_ == 0)
{
v___y_11403_ = v___x_11419_;
v___y_11404_ = v___y_11418_;
v___y_11405_ = v___y_11415_;
v___y_11406_ = v_notDelivered_11420_;
v___y_11407_ = v___y_11416_;
v___y_11408_ = v___y_11417_;
v___y_11409_ = v_serverUnlisted_11421_;
v___y_11410_ = v___y_11418_;
v___y_11411_ = v___y_11418_;
goto v___jp_11402_;
}
else
{
if (v_notDelivered_11420_ == 0)
{
v___y_11403_ = v___x_11419_;
v___y_11404_ = v_notDelivered_11420_;
v___y_11405_ = v___y_11415_;
v___y_11406_ = v_notDelivered_11420_;
v___y_11407_ = v___y_11416_;
v___y_11408_ = v___y_11417_;
v___y_11409_ = v_serverUnlisted_11421_;
v___y_11410_ = v___y_11418_;
v___y_11411_ = v_notDelivered_11420_;
goto v___jp_11402_;
}
else
{
uint8_t v___x_11422_; uint8_t v___x_11423_;
v___x_11422_ = lean_uint64_dec_eq(v_deliveredMsgId_11193_, v_clientMsgId_11191_);
v___x_11423_ = lean_uint64_dec_eq(v_deliveredMsgId_11193_, v___y_11414_);
if (v___x_11423_ == 0)
{
v___y_11403_ = v___x_11419_;
v___y_11404_ = v___x_11422_;
v___y_11405_ = v___y_11415_;
v___y_11406_ = v_notDelivered_11420_;
v___y_11407_ = v___y_11416_;
v___y_11408_ = v___y_11417_;
v___y_11409_ = v_serverUnlisted_11421_;
v___y_11410_ = v___y_11418_;
v___y_11411_ = v___x_11423_;
goto v___jp_11402_;
}
else
{
uint8_t v___x_11424_;
v___x_11424_ = lean_uint8_dec_eq(v_contentMatched_11198_, v___x_11236_);
if (v___x_11424_ == 0)
{
v___y_11403_ = v___x_11419_;
v___y_11404_ = v___x_11422_;
v___y_11405_ = v___y_11415_;
v___y_11406_ = v_notDelivered_11420_;
v___y_11407_ = v___y_11416_;
v___y_11408_ = v___y_11417_;
v___y_11409_ = v_serverUnlisted_11421_;
v___y_11410_ = v___y_11418_;
v___y_11411_ = v___x_11424_;
goto v___jp_11402_;
}
else
{
uint8_t v___x_11425_;
v___x_11425_ = lean_uint64_dec_lt(v_postedAfterSeq_11194_, v_turnSeq_11195_);
v___y_11403_ = v___x_11419_;
v___y_11404_ = v___x_11422_;
v___y_11405_ = v___y_11415_;
v___y_11406_ = v_notDelivered_11420_;
v___y_11407_ = v___y_11416_;
v___y_11408_ = v___y_11417_;
v___y_11409_ = v_serverUnlisted_11421_;
v___y_11410_ = v___y_11418_;
v___y_11411_ = v___x_11425_;
goto v___jp_11402_;
}
}
}
}
}
v___jp_11426_:
{
if (v_opOk_11235_ == 0)
{
goto v___jp_11230_;
}
else
{
if (v___y_11427_ == 0)
{
goto v___jp_11230_;
}
else
{
uint32_t v___x_11428_; uint8_t v___x_11429_;
v___x_11428_ = 0;
v___x_11429_ = lean_uint32_dec_eq(v_serverRev_11188_, v___x_11428_);
if (v___x_11429_ == 0)
{
uint64_t v___x_11430_; uint8_t v___x_11431_;
v___x_11430_ = 0ULL;
v___x_11431_ = lean_uint64_dec_eq(v_clientMsgId_11191_, v___x_11430_);
if (v___x_11431_ == 0)
{
v___y_11414_ = v___x_11430_;
v___y_11415_ = v___x_11428_;
v___y_11416_ = v___x_11429_;
v___y_11417_ = v___y_11427_;
v___y_11418_ = v___y_11427_;
goto v___jp_11413_;
}
else
{
v___y_11414_ = v___x_11430_;
v___y_11415_ = v___x_11428_;
v___y_11416_ = v___x_11429_;
v___y_11417_ = v___y_11427_;
v___y_11418_ = v___x_11429_;
goto v___jp_11413_;
}
}
else
{
goto v___jp_11230_;
}
}
}
}
}
}

LEAN_EXPORT uint64_t orb_transport_epoch_step(uint8_t v_mode_11464_, uint8_t v_eventKind_11465_, uint8_t v_everReady_11466_, uint8_t v_stickyUnsupported_11467_, uint8_t v_endpointClass_11468_, uint8_t v_prevEndpointClass_11469_, uint8_t v_hasSinceSeq_11470_, uint32_t v_failureStreak_11471_, uint32_t v_failThreshold_11472_, uint32_t v_httpStatus_11473_, uint32_t v_sinceSeq32_11474_, uint64_t v_nowMs_11475_, uint64_t v_cooldownUntilMs_11476_){
_start:
{
uint32_t v___y_11478_; uint32_t v___y_11479_; uint32_t v___y_11486_; uint32_t v___y_11487_; uint32_t v___y_11488_; uint32_t v___y_11489_; uint32_t v___y_11490_; uint32_t v___y_11491_; uint8_t v___y_11492_; uint8_t v___y_11493_; uint32_t v___y_11494_; uint32_t v___y_11506_; uint32_t v___y_11507_; uint32_t v___y_11508_; uint32_t v___y_11509_; uint32_t v___y_11510_; uint8_t v___y_11511_; uint8_t v___y_11512_; uint32_t v___y_11515_; uint32_t v___y_11516_; uint32_t v___y_11517_; uint32_t v___y_11518_; uint8_t v___y_11519_; uint8_t v___y_11520_; uint32_t v___y_11521_; uint32_t v___y_11526_; uint32_t v___y_11527_; uint8_t v___y_11528_; uint32_t v___y_11529_; uint8_t v___y_11530_; uint8_t v___y_11531_; uint32_t v___y_11532_; uint32_t v___y_11539_; uint32_t v___y_11540_; uint8_t v___y_11541_; uint8_t v___y_11542_; uint8_t v___y_11543_; uint32_t v___y_11544_; uint32_t v___y_11547_; uint32_t v___y_11548_; uint8_t v___y_11549_; uint8_t v___y_11550_; uint8_t v___y_11551_; uint32_t v___y_11555_; uint32_t v___y_11556_; uint8_t v___y_11557_; uint8_t v___y_11558_; uint8_t v___y_11559_; uint8_t v___y_11560_; uint32_t v___y_11563_; uint32_t v___y_11564_; uint8_t v___y_11565_; uint8_t v___y_11566_; uint8_t v___y_11567_; uint8_t v___y_11568_; uint32_t v___y_11571_; uint32_t v___y_11572_; uint8_t v___y_11573_; uint8_t v___y_11574_; uint8_t v___y_11575_; uint8_t v___y_11576_; uint8_t v___y_11577_; uint8_t v___x_11578_; uint32_t v___y_11580_; uint32_t v___y_11581_; uint8_t v___y_11582_; uint8_t v___y_11583_; uint8_t v___y_11584_; uint8_t v___y_11585_; uint8_t v___y_11586_; uint32_t v___y_11591_; uint32_t v___y_11592_; uint8_t v___y_11593_; uint8_t v___y_11594_; uint8_t v___y_11595_; uint8_t v___y_11596_; uint8_t v___y_11597_; uint32_t v___y_11598_; uint32_t v___y_11610_; uint32_t v___y_11611_; uint8_t v___y_11612_; uint8_t v___y_11613_; uint8_t v___y_11614_; uint8_t v___y_11615_; uint8_t v___y_11616_; uint8_t v___y_11617_; uint32_t v___y_11623_; uint32_t v___y_11624_; uint8_t v___y_11625_; uint8_t v___y_11626_; uint8_t v___y_11627_; uint8_t v___y_11628_; uint32_t v___y_11629_; uint8_t v___y_11630_; uint8_t v___y_11631_; uint8_t v___y_11632_; uint32_t v___y_11638_; uint32_t v___y_11639_; uint8_t v___y_11640_; uint8_t v___y_11641_; uint8_t v___y_11642_; uint8_t v___y_11643_; uint8_t v___y_11644_; uint32_t v___y_11645_; uint32_t v___y_11654_; uint8_t v___y_11655_; uint8_t v___y_11656_; uint8_t v___y_11657_; uint8_t v___y_11658_; uint8_t v___y_11659_; uint32_t v___y_11660_; uint8_t v___y_11663_; uint8_t v___y_11664_; uint8_t v___y_11665_; uint8_t v___y_11666_; uint8_t v___y_11667_; uint8_t v___y_11673_; uint8_t v___y_11674_; uint8_t v___y_11675_; uint8_t v___y_11676_; uint8_t v___y_11681_; uint8_t v___y_11682_; uint8_t v___y_11683_; uint8_t v___y_11686_; uint8_t v___x_11696_;
v___x_11578_ = 2;
v___x_11696_ = lean_uint8_dec_le(v_mode_11464_, v___x_11578_);
if (v___x_11696_ == 0)
{
v___y_11686_ = v___x_11696_;
goto v___jp_11685_;
}
else
{
uint8_t v___x_11697_; uint8_t v___x_11698_;
v___x_11697_ = 4;
v___x_11698_ = lean_uint8_dec_le(v_eventKind_11465_, v___x_11697_);
if (v___x_11698_ == 0)
{
v___y_11686_ = v___x_11698_;
goto v___jp_11685_;
}
else
{
uint8_t v___x_11699_; uint8_t v___x_11700_;
v___x_11699_ = 1;
v___x_11700_ = lean_uint8_dec_le(v_everReady_11466_, v___x_11699_);
if (v___x_11700_ == 0)
{
v___y_11686_ = v___x_11700_;
goto v___jp_11685_;
}
else
{
uint8_t v___x_11701_;
v___x_11701_ = lean_uint8_dec_le(v_stickyUnsupported_11467_, v___x_11699_);
if (v___x_11701_ == 0)
{
v___y_11686_ = v___x_11701_;
goto v___jp_11685_;
}
else
{
uint8_t v___x_11702_; uint8_t v___x_11703_;
v___x_11702_ = 3;
v___x_11703_ = lean_uint8_dec_le(v_endpointClass_11468_, v___x_11702_);
if (v___x_11703_ == 0)
{
v___y_11686_ = v___x_11703_;
goto v___jp_11685_;
}
else
{
uint8_t v___x_11704_;
v___x_11704_ = lean_uint8_dec_le(v_prevEndpointClass_11469_, v___x_11702_);
if (v___x_11704_ == 0)
{
v___y_11686_ = v___x_11704_;
goto v___jp_11685_;
}
else
{
uint8_t v___x_11705_;
v___x_11705_ = lean_uint8_dec_le(v_hasSinceSeq_11470_, v___x_11699_);
if (v___x_11705_ == 0)
{
v___y_11686_ = v___x_11705_;
goto v___jp_11685_;
}
else
{
uint32_t v___x_11706_; uint8_t v___x_11707_;
v___x_11706_ = 1;
v___x_11707_ = lean_uint32_dec_le(v___x_11706_, v_failThreshold_11472_);
v___y_11686_ = v___x_11707_;
goto v___jp_11685_;
}
}
}
}
}
}
}
v___jp_11477_:
{
uint64_t v___x_11480_; uint64_t v___x_11481_; uint64_t v___x_11482_; uint64_t v___x_11483_; uint64_t v___x_11484_;
v___x_11480_ = lean_uint32_to_uint64(v___y_11479_);
v___x_11481_ = lean_uint32_to_uint64(v___y_11478_);
v___x_11482_ = 32ULL;
v___x_11483_ = lean_uint64_shift_left(v___x_11481_, v___x_11482_);
v___x_11484_ = lean_uint64_lor(v___x_11480_, v___x_11483_);
return v___x_11484_;
}
v___jp_11485_:
{
if (v___y_11493_ == 0)
{
uint32_t v___x_11495_; uint32_t v___x_11496_; uint32_t v___x_11497_; uint32_t v___x_11498_; uint32_t v___x_11499_; uint32_t v___x_11500_; uint32_t v___x_11501_; uint32_t v___x_11502_; uint32_t v___x_11503_; uint32_t v___x_11504_;
v___x_11495_ = lean_uint8_to_uint32(v___y_11492_);
v___x_11496_ = 256;
v___x_11497_ = lean_uint32_lor(v___x_11495_, v___x_11496_);
v___x_11498_ = lean_uint32_lor(v___x_11497_, v___y_11489_);
v___x_11499_ = lean_uint32_lor(v___x_11498_, v___y_11491_);
v___x_11500_ = lean_uint32_lor(v___x_11499_, v___y_11488_);
v___x_11501_ = lean_uint32_lor(v___x_11500_, v___y_11490_);
v___x_11502_ = 16;
v___x_11503_ = lean_uint32_shift_left(v___y_11487_, v___x_11502_);
v___x_11504_ = lean_uint32_lor(v___x_11501_, v___x_11503_);
v___y_11478_ = v___y_11494_;
v___y_11479_ = v___x_11504_;
goto v___jp_11477_;
}
else
{
v___y_11478_ = v___y_11494_;
v___y_11479_ = v___y_11486_;
goto v___jp_11477_;
}
}
v___jp_11505_:
{
uint32_t v___x_11513_;
v___x_11513_ = 0;
v___y_11486_ = v___y_11506_;
v___y_11487_ = v___y_11507_;
v___y_11488_ = v___y_11508_;
v___y_11489_ = v___y_11509_;
v___y_11490_ = v___x_11513_;
v___y_11491_ = v___y_11510_;
v___y_11492_ = v___y_11511_;
v___y_11493_ = v___y_11512_;
v___y_11494_ = v___x_11513_;
goto v___jp_11485_;
}
v___jp_11514_:
{
uint8_t v___x_11522_; uint8_t v___x_11523_;
v___x_11522_ = 1;
v___x_11523_ = lean_uint8_dec_eq(v_hasSinceSeq_11470_, v___x_11522_);
if (v___x_11523_ == 0)
{
v___y_11506_ = v___y_11515_;
v___y_11507_ = v___y_11516_;
v___y_11508_ = v___y_11517_;
v___y_11509_ = v___y_11518_;
v___y_11510_ = v___y_11521_;
v___y_11511_ = v___y_11519_;
v___y_11512_ = v___y_11520_;
goto v___jp_11505_;
}
else
{
uint32_t v___x_11524_;
v___x_11524_ = 4096;
v___y_11486_ = v___y_11515_;
v___y_11487_ = v___y_11516_;
v___y_11488_ = v___y_11517_;
v___y_11489_ = v___y_11518_;
v___y_11490_ = v___x_11524_;
v___y_11491_ = v___y_11521_;
v___y_11492_ = v___y_11519_;
v___y_11493_ = v___y_11520_;
v___y_11494_ = v_sinceSeq32_11474_;
goto v___jp_11485_;
}
}
v___jp_11525_:
{
if (v___y_11528_ == 0)
{
uint32_t v___x_11533_;
v___x_11533_ = 0;
v___y_11506_ = v___y_11526_;
v___y_11507_ = v___y_11527_;
v___y_11508_ = v___y_11529_;
v___y_11509_ = v___y_11532_;
v___y_11510_ = v___x_11533_;
v___y_11511_ = v___y_11530_;
v___y_11512_ = v___y_11531_;
goto v___jp_11505_;
}
else
{
uint8_t v___x_11534_; uint8_t v___x_11535_;
v___x_11534_ = 1;
v___x_11535_ = lean_uint8_dec_eq(v___y_11530_, v___x_11534_);
if (v___x_11535_ == 0)
{
uint32_t v___x_11536_;
v___x_11536_ = 0;
v___y_11515_ = v___y_11526_;
v___y_11516_ = v___y_11527_;
v___y_11517_ = v___y_11529_;
v___y_11518_ = v___y_11532_;
v___y_11519_ = v___y_11530_;
v___y_11520_ = v___y_11531_;
v___y_11521_ = v___x_11536_;
goto v___jp_11514_;
}
else
{
uint32_t v___x_11537_;
v___x_11537_ = 1024;
v___y_11515_ = v___y_11526_;
v___y_11516_ = v___y_11527_;
v___y_11517_ = v___y_11529_;
v___y_11518_ = v___y_11532_;
v___y_11519_ = v___y_11530_;
v___y_11520_ = v___y_11531_;
v___y_11521_ = v___x_11537_;
goto v___jp_11514_;
}
}
}
v___jp_11538_:
{
uint32_t v___x_11545_;
v___x_11545_ = 0;
v___y_11526_ = v___y_11539_;
v___y_11527_ = v___y_11540_;
v___y_11528_ = v___y_11541_;
v___y_11529_ = v___y_11544_;
v___y_11530_ = v___y_11542_;
v___y_11531_ = v___y_11543_;
v___y_11532_ = v___x_11545_;
goto v___jp_11525_;
}
v___jp_11546_:
{
uint32_t v___x_11552_; uint32_t v___x_11553_;
v___x_11552_ = 0;
v___x_11553_ = 512;
v___y_11526_ = v___y_11547_;
v___y_11527_ = v___y_11548_;
v___y_11528_ = v___y_11549_;
v___y_11529_ = v___x_11552_;
v___y_11530_ = v___y_11550_;
v___y_11531_ = v___y_11551_;
v___y_11532_ = v___x_11553_;
goto v___jp_11525_;
}
v___jp_11554_:
{
if (v___y_11558_ == 0)
{
uint32_t v___x_11561_;
v___x_11561_ = 0;
v___y_11539_ = v___y_11555_;
v___y_11540_ = v___y_11556_;
v___y_11541_ = v___y_11557_;
v___y_11542_ = v___y_11559_;
v___y_11543_ = v___y_11560_;
v___y_11544_ = v___x_11561_;
goto v___jp_11538_;
}
else
{
v___y_11547_ = v___y_11555_;
v___y_11548_ = v___y_11556_;
v___y_11549_ = v___y_11557_;
v___y_11550_ = v___y_11559_;
v___y_11551_ = v___y_11560_;
goto v___jp_11546_;
}
}
v___jp_11562_:
{
if (v___y_11566_ == 0)
{
uint32_t v___x_11569_;
v___x_11569_ = 2048;
v___y_11539_ = v___y_11563_;
v___y_11540_ = v___y_11564_;
v___y_11541_ = v___y_11565_;
v___y_11542_ = v___y_11567_;
v___y_11543_ = v___y_11568_;
v___y_11544_ = v___x_11569_;
goto v___jp_11538_;
}
else
{
v___y_11547_ = v___y_11563_;
v___y_11548_ = v___y_11564_;
v___y_11549_ = v___y_11565_;
v___y_11550_ = v___y_11567_;
v___y_11551_ = v___y_11568_;
goto v___jp_11546_;
}
}
v___jp_11570_:
{
if (v___y_11577_ == 0)
{
v___y_11555_ = v___y_11571_;
v___y_11556_ = v___y_11572_;
v___y_11557_ = v___y_11573_;
v___y_11558_ = v___y_11574_;
v___y_11559_ = v___y_11575_;
v___y_11560_ = v___y_11576_;
goto v___jp_11554_;
}
else
{
v___y_11563_ = v___y_11571_;
v___y_11564_ = v___y_11572_;
v___y_11565_ = v___y_11573_;
v___y_11566_ = v___y_11574_;
v___y_11567_ = v___y_11575_;
v___y_11568_ = v___y_11576_;
goto v___jp_11562_;
}
}
v___jp_11579_:
{
if (v___y_11582_ == 0)
{
v___y_11555_ = v___y_11580_;
v___y_11556_ = v___y_11581_;
v___y_11557_ = v___y_11582_;
v___y_11558_ = v___y_11583_;
v___y_11559_ = v___y_11586_;
v___y_11560_ = v___y_11585_;
goto v___jp_11554_;
}
else
{
uint8_t v___x_11587_; uint8_t v___x_11588_;
v___x_11587_ = 1;
v___x_11588_ = lean_uint8_dec_eq(v_mode_11464_, v___x_11587_);
if (v___x_11588_ == 0)
{
v___y_11571_ = v___y_11580_;
v___y_11572_ = v___y_11581_;
v___y_11573_ = v___y_11582_;
v___y_11574_ = v___y_11583_;
v___y_11575_ = v___y_11586_;
v___y_11576_ = v___y_11585_;
v___y_11577_ = v___y_11584_;
goto v___jp_11570_;
}
else
{
uint8_t v___x_11589_;
v___x_11589_ = lean_uint8_dec_eq(v___y_11586_, v___x_11578_);
if (v___x_11589_ == 0)
{
v___y_11571_ = v___y_11580_;
v___y_11572_ = v___y_11581_;
v___y_11573_ = v___y_11582_;
v___y_11574_ = v___y_11583_;
v___y_11575_ = v___y_11586_;
v___y_11576_ = v___y_11585_;
v___y_11577_ = v___y_11584_;
goto v___jp_11570_;
}
else
{
v___y_11563_ = v___y_11580_;
v___y_11564_ = v___y_11581_;
v___y_11565_ = v___y_11582_;
v___y_11566_ = v___y_11583_;
v___y_11567_ = v___y_11586_;
v___y_11568_ = v___y_11585_;
goto v___jp_11562_;
}
}
}
}
v___jp_11590_:
{
if (v___y_11595_ == 0)
{
uint8_t v___x_11599_; uint8_t v___x_11600_;
v___x_11599_ = 0;
v___x_11600_ = lean_uint8_dec_eq(v_eventKind_11465_, v___x_11599_);
if (v___x_11600_ == 0)
{
if (v___y_11593_ == 0)
{
uint8_t v___x_11601_; uint8_t v___x_11602_;
v___x_11601_ = 3;
v___x_11602_ = lean_uint8_dec_eq(v_eventKind_11465_, v___x_11601_);
if (v___x_11602_ == 0)
{
v___y_11580_ = v___y_11592_;
v___y_11581_ = v___y_11598_;
v___y_11582_ = v___y_11594_;
v___y_11583_ = v___y_11595_;
v___y_11584_ = v___y_11596_;
v___y_11585_ = v___y_11597_;
v___y_11586_ = v_mode_11464_;
goto v___jp_11579_;
}
else
{
uint8_t v___x_11603_; uint8_t v___x_11604_;
v___x_11603_ = 1;
v___x_11604_ = lean_uint8_dec_eq(v_mode_11464_, v___x_11603_);
if (v___x_11604_ == 0)
{
v___y_11580_ = v___y_11592_;
v___y_11581_ = v___y_11598_;
v___y_11582_ = v___y_11594_;
v___y_11583_ = v___y_11595_;
v___y_11584_ = v___y_11596_;
v___y_11585_ = v___y_11597_;
v___y_11586_ = v_mode_11464_;
goto v___jp_11579_;
}
else
{
uint8_t v___x_11605_;
v___x_11605_ = lean_uint64_dec_le(v_cooldownUntilMs_11476_, v_nowMs_11475_);
if (v___x_11605_ == 0)
{
v___y_11580_ = v___y_11592_;
v___y_11581_ = v___y_11598_;
v___y_11582_ = v___y_11594_;
v___y_11583_ = v___y_11595_;
v___y_11584_ = v___y_11596_;
v___y_11585_ = v___y_11597_;
v___y_11586_ = v_mode_11464_;
goto v___jp_11579_;
}
else
{
v___y_11580_ = v___y_11592_;
v___y_11581_ = v___y_11598_;
v___y_11582_ = v___y_11594_;
v___y_11583_ = v___y_11595_;
v___y_11584_ = v___y_11596_;
v___y_11585_ = v___y_11597_;
v___y_11586_ = v___x_11578_;
goto v___jp_11579_;
}
}
}
}
else
{
uint8_t v___x_11606_;
v___x_11606_ = lean_uint32_dec_le(v_failThreshold_11472_, v___y_11591_);
if (v___x_11606_ == 0)
{
v___y_11580_ = v___y_11592_;
v___y_11581_ = v___y_11598_;
v___y_11582_ = v___y_11594_;
v___y_11583_ = v___y_11595_;
v___y_11584_ = v___y_11596_;
v___y_11585_ = v___y_11597_;
v___y_11586_ = v___x_11599_;
goto v___jp_11579_;
}
else
{
uint8_t v___x_11607_;
v___x_11607_ = 1;
v___y_11580_ = v___y_11592_;
v___y_11581_ = v___y_11598_;
v___y_11582_ = v___y_11594_;
v___y_11583_ = v___y_11595_;
v___y_11584_ = v___y_11596_;
v___y_11585_ = v___y_11597_;
v___y_11586_ = v___x_11607_;
goto v___jp_11579_;
}
}
}
else
{
v___y_11580_ = v___y_11592_;
v___y_11581_ = v___y_11598_;
v___y_11582_ = v___y_11594_;
v___y_11583_ = v___y_11595_;
v___y_11584_ = v___y_11596_;
v___y_11585_ = v___y_11597_;
v___y_11586_ = v___x_11599_;
goto v___jp_11579_;
}
}
else
{
uint8_t v___x_11608_;
v___x_11608_ = 1;
v___y_11580_ = v___y_11592_;
v___y_11581_ = v___y_11598_;
v___y_11582_ = v___y_11594_;
v___y_11583_ = v___y_11595_;
v___y_11584_ = v___y_11596_;
v___y_11585_ = v___y_11597_;
v___y_11586_ = v___x_11608_;
goto v___jp_11579_;
}
}
v___jp_11609_:
{
uint32_t v___x_11618_;
v___x_11618_ = 0;
if (v___y_11614_ == 0)
{
v___y_11591_ = v___y_11611_;
v___y_11592_ = v___y_11610_;
v___y_11593_ = v___y_11613_;
v___y_11594_ = v___y_11612_;
v___y_11595_ = v___y_11615_;
v___y_11596_ = v___y_11616_;
v___y_11597_ = v___y_11617_;
v___y_11598_ = v___x_11618_;
goto v___jp_11590_;
}
else
{
uint8_t v___x_11619_; uint8_t v___x_11620_;
v___x_11619_ = 1;
v___x_11620_ = lean_uint8_dec_eq(v_mode_11464_, v___x_11619_);
if (v___x_11620_ == 0)
{
if (v___y_11616_ == 0)
{
uint8_t v___x_11621_;
v___x_11621_ = 0;
v___y_11580_ = v___y_11610_;
v___y_11581_ = v___x_11618_;
v___y_11582_ = v___y_11612_;
v___y_11583_ = v___y_11615_;
v___y_11584_ = v___y_11616_;
v___y_11585_ = v___y_11617_;
v___y_11586_ = v___x_11621_;
goto v___jp_11579_;
}
else
{
v___y_11580_ = v___y_11610_;
v___y_11581_ = v___x_11618_;
v___y_11582_ = v___y_11612_;
v___y_11583_ = v___y_11615_;
v___y_11584_ = v___y_11616_;
v___y_11585_ = v___y_11617_;
v___y_11586_ = v___x_11578_;
goto v___jp_11579_;
}
}
else
{
v___y_11580_ = v___y_11610_;
v___y_11581_ = v___x_11618_;
v___y_11582_ = v___y_11612_;
v___y_11583_ = v___y_11615_;
v___y_11584_ = v___y_11616_;
v___y_11585_ = v___y_11617_;
v___y_11586_ = v___x_11578_;
goto v___jp_11579_;
}
}
}
v___jp_11622_:
{
uint8_t v___x_11633_; uint8_t v___x_11634_;
v___x_11633_ = 0;
v___x_11634_ = lean_uint8_dec_eq(v_eventKind_11465_, v___x_11633_);
if (v___x_11634_ == 0)
{
if (v___y_11627_ == 0)
{
if (v___y_11628_ == 0)
{
if (v___y_11626_ == 0)
{
uint8_t v___x_11635_;
v___x_11635_ = lean_uint32_dec_le(v_failureStreak_11471_, v___y_11623_);
if (v___x_11635_ == 0)
{
v___y_11591_ = v___y_11624_;
v___y_11592_ = v___y_11623_;
v___y_11593_ = v___y_11626_;
v___y_11594_ = v___y_11625_;
v___y_11595_ = v___y_11632_;
v___y_11596_ = v___y_11630_;
v___y_11597_ = v___y_11631_;
v___y_11598_ = v___y_11623_;
goto v___jp_11590_;
}
else
{
v___y_11591_ = v___y_11624_;
v___y_11592_ = v___y_11623_;
v___y_11593_ = v___y_11626_;
v___y_11594_ = v___y_11625_;
v___y_11595_ = v___y_11632_;
v___y_11596_ = v___y_11630_;
v___y_11597_ = v___y_11631_;
v___y_11598_ = v_failureStreak_11471_;
goto v___jp_11590_;
}
}
else
{
v___y_11591_ = v___y_11624_;
v___y_11592_ = v___y_11623_;
v___y_11593_ = v___y_11626_;
v___y_11594_ = v___y_11625_;
v___y_11595_ = v___y_11632_;
v___y_11596_ = v___y_11630_;
v___y_11597_ = v___y_11631_;
v___y_11598_ = v___y_11624_;
goto v___jp_11590_;
}
}
else
{
uint8_t v___x_11636_;
v___x_11636_ = lean_uint32_dec_le(v___y_11629_, v___y_11624_);
if (v___x_11636_ == 0)
{
v___y_11591_ = v___y_11624_;
v___y_11592_ = v___y_11623_;
v___y_11593_ = v___y_11626_;
v___y_11594_ = v___y_11625_;
v___y_11595_ = v___y_11632_;
v___y_11596_ = v___y_11630_;
v___y_11597_ = v___y_11631_;
v___y_11598_ = v___y_11629_;
goto v___jp_11590_;
}
else
{
v___y_11591_ = v___y_11624_;
v___y_11592_ = v___y_11623_;
v___y_11593_ = v___y_11626_;
v___y_11594_ = v___y_11625_;
v___y_11595_ = v___y_11632_;
v___y_11596_ = v___y_11630_;
v___y_11597_ = v___y_11631_;
v___y_11598_ = v___y_11624_;
goto v___jp_11590_;
}
}
}
else
{
v___y_11610_ = v___y_11623_;
v___y_11611_ = v___y_11624_;
v___y_11612_ = v___y_11625_;
v___y_11613_ = v___y_11626_;
v___y_11614_ = v___y_11627_;
v___y_11615_ = v___y_11632_;
v___y_11616_ = v___y_11630_;
v___y_11617_ = v___y_11631_;
goto v___jp_11609_;
}
}
else
{
v___y_11610_ = v___y_11623_;
v___y_11611_ = v___y_11624_;
v___y_11612_ = v___y_11625_;
v___y_11613_ = v___y_11626_;
v___y_11614_ = v___y_11627_;
v___y_11615_ = v___y_11632_;
v___y_11616_ = v___y_11630_;
v___y_11617_ = v___y_11631_;
goto v___jp_11609_;
}
}
v___jp_11637_:
{
if (v___y_11640_ == 0)
{
uint8_t v___x_11646_; uint8_t v___x_11647_; uint8_t v___x_11648_; uint8_t v___x_11649_;
v___x_11646_ = 1;
v___x_11647_ = 1;
v___x_11648_ = lean_uint8_dec_eq(v_stickyUnsupported_11467_, v___x_11647_);
v___x_11649_ = lean_uint32_dec_le(v_failureStreak_11471_, v___y_11638_);
if (v___x_11649_ == 0)
{
v___y_11555_ = v___y_11638_;
v___y_11556_ = v___y_11638_;
v___y_11557_ = v___y_11640_;
v___y_11558_ = v___x_11648_;
v___y_11559_ = v_mode_11464_;
v___y_11560_ = v___x_11646_;
goto v___jp_11554_;
}
else
{
v___y_11555_ = v___y_11638_;
v___y_11556_ = v_failureStreak_11471_;
v___y_11557_ = v___y_11640_;
v___y_11558_ = v___x_11648_;
v___y_11559_ = v_mode_11464_;
v___y_11560_ = v___x_11646_;
goto v___jp_11554_;
}
}
else
{
uint8_t v___x_11650_;
v___x_11650_ = 0;
if (v___y_11642_ == 0)
{
if (v___y_11643_ == 0)
{
uint8_t v___x_11651_; uint8_t v___x_11652_;
v___x_11651_ = 1;
v___x_11652_ = lean_uint8_dec_eq(v_stickyUnsupported_11467_, v___x_11651_);
v___y_11623_ = v___y_11638_;
v___y_11624_ = v___y_11639_;
v___y_11625_ = v___y_11640_;
v___y_11626_ = v___y_11641_;
v___y_11627_ = v___y_11642_;
v___y_11628_ = v___y_11643_;
v___y_11629_ = v___y_11645_;
v___y_11630_ = v___y_11644_;
v___y_11631_ = v___x_11650_;
v___y_11632_ = v___x_11652_;
goto v___jp_11622_;
}
else
{
v___y_11623_ = v___y_11638_;
v___y_11624_ = v___y_11639_;
v___y_11625_ = v___y_11640_;
v___y_11626_ = v___y_11641_;
v___y_11627_ = v___y_11642_;
v___y_11628_ = v___y_11643_;
v___y_11629_ = v___y_11645_;
v___y_11630_ = v___y_11644_;
v___y_11631_ = v___x_11650_;
v___y_11632_ = v___y_11643_;
goto v___jp_11622_;
}
}
else
{
v___y_11623_ = v___y_11638_;
v___y_11624_ = v___y_11639_;
v___y_11625_ = v___y_11640_;
v___y_11626_ = v___y_11641_;
v___y_11627_ = v___y_11642_;
v___y_11628_ = v___y_11643_;
v___y_11629_ = v___y_11645_;
v___y_11630_ = v___y_11644_;
v___y_11631_ = v___x_11650_;
v___y_11632_ = v___x_11650_;
goto v___jp_11622_;
}
}
}
v___jp_11653_:
{
uint8_t v___x_11661_;
v___x_11661_ = lean_uint32_dec_le(v_failThreshold_11472_, v___y_11654_);
if (v___x_11661_ == 0)
{
v___y_11638_ = v___y_11654_;
v___y_11639_ = v___y_11660_;
v___y_11640_ = v___y_11656_;
v___y_11641_ = v___y_11655_;
v___y_11642_ = v___y_11657_;
v___y_11643_ = v___y_11658_;
v___y_11644_ = v___y_11659_;
v___y_11645_ = v___y_11654_;
goto v___jp_11637_;
}
else
{
v___y_11638_ = v___y_11654_;
v___y_11639_ = v___y_11660_;
v___y_11640_ = v___y_11656_;
v___y_11641_ = v___y_11655_;
v___y_11642_ = v___y_11657_;
v___y_11643_ = v___y_11658_;
v___y_11644_ = v___y_11659_;
v___y_11645_ = v_failThreshold_11472_;
goto v___jp_11637_;
}
}
v___jp_11662_:
{
uint32_t v___x_11668_; uint8_t v___x_11669_;
v___x_11668_ = 255;
v___x_11669_ = lean_uint32_dec_lt(v_failureStreak_11471_, v___x_11668_);
if (v___x_11669_ == 0)
{
v___y_11654_ = v___x_11668_;
v___y_11655_ = v___y_11667_;
v___y_11656_ = v___y_11663_;
v___y_11657_ = v___y_11664_;
v___y_11658_ = v___y_11665_;
v___y_11659_ = v___y_11666_;
v___y_11660_ = v___x_11668_;
goto v___jp_11653_;
}
else
{
uint32_t v___x_11670_; uint32_t v___x_11671_;
v___x_11670_ = 1;
v___x_11671_ = lean_uint32_add(v_failureStreak_11471_, v___x_11670_);
v___y_11654_ = v___x_11668_;
v___y_11655_ = v___y_11667_;
v___y_11656_ = v___y_11663_;
v___y_11657_ = v___y_11664_;
v___y_11658_ = v___y_11665_;
v___y_11659_ = v___y_11666_;
v___y_11660_ = v___x_11671_;
goto v___jp_11653_;
}
}
v___jp_11672_:
{
uint8_t v___x_11677_; uint8_t v___x_11678_;
v___x_11677_ = 1;
v___x_11678_ = lean_uint8_dec_eq(v_eventKind_11465_, v___x_11677_);
if (v___x_11678_ == 0)
{
uint8_t v___x_11679_;
v___x_11679_ = lean_uint8_dec_eq(v_eventKind_11465_, v___x_11578_);
if (v___x_11679_ == 0)
{
v___y_11663_ = v___y_11673_;
v___y_11664_ = v___y_11674_;
v___y_11665_ = v___y_11676_;
v___y_11666_ = v___y_11675_;
v___y_11667_ = v___x_11679_;
goto v___jp_11662_;
}
else
{
if (v___y_11676_ == 0)
{
v___y_11663_ = v___y_11673_;
v___y_11664_ = v___y_11674_;
v___y_11665_ = v___y_11676_;
v___y_11666_ = v___y_11675_;
v___y_11667_ = v___x_11679_;
goto v___jp_11662_;
}
else
{
v___y_11663_ = v___y_11673_;
v___y_11664_ = v___y_11674_;
v___y_11665_ = v___y_11676_;
v___y_11666_ = v___y_11675_;
v___y_11667_ = v___x_11678_;
goto v___jp_11662_;
}
}
}
else
{
v___y_11663_ = v___y_11673_;
v___y_11664_ = v___y_11674_;
v___y_11665_ = v___y_11676_;
v___y_11666_ = v___y_11675_;
v___y_11667_ = v___x_11678_;
goto v___jp_11662_;
}
}
v___jp_11680_:
{
uint8_t v___x_11684_;
v___x_11684_ = 0;
v___y_11663_ = v___y_11681_;
v___y_11664_ = v___y_11683_;
v___y_11665_ = v___x_11684_;
v___y_11666_ = v___y_11682_;
v___y_11667_ = v___x_11684_;
goto v___jp_11662_;
}
v___jp_11685_:
{
uint8_t v___x_11687_; uint8_t v___x_11688_;
v___x_11687_ = 4;
v___x_11688_ = lean_uint8_dec_eq(v_eventKind_11465_, v___x_11687_);
if (v___x_11688_ == 0)
{
uint8_t v___x_11689_;
v___x_11689_ = lean_uint8_dec_eq(v_endpointClass_11468_, v_prevEndpointClass_11469_);
if (v___x_11689_ == 0)
{
uint8_t v___x_11690_;
v___x_11690_ = 1;
v___y_11681_ = v___y_11686_;
v___y_11682_ = v___x_11688_;
v___y_11683_ = v___x_11690_;
goto v___jp_11680_;
}
else
{
uint8_t v___x_11691_;
v___x_11691_ = lean_uint8_dec_eq(v_eventKind_11465_, v___x_11578_);
if (v___x_11691_ == 0)
{
v___y_11673_ = v___y_11686_;
v___y_11674_ = v___x_11688_;
v___y_11675_ = v___x_11688_;
v___y_11676_ = v___x_11691_;
goto v___jp_11672_;
}
else
{
uint32_t v___x_11692_; uint8_t v___x_11693_;
v___x_11692_ = 404;
v___x_11693_ = lean_uint32_dec_eq(v_httpStatus_11473_, v___x_11692_);
if (v___x_11693_ == 0)
{
uint32_t v___x_11694_; uint8_t v___x_11695_;
v___x_11694_ = 501;
v___x_11695_ = lean_uint32_dec_eq(v_httpStatus_11473_, v___x_11694_);
v___y_11673_ = v___y_11686_;
v___y_11674_ = v___x_11688_;
v___y_11675_ = v___x_11688_;
v___y_11676_ = v___x_11695_;
goto v___jp_11672_;
}
else
{
v___y_11673_ = v___y_11686_;
v___y_11674_ = v___x_11688_;
v___y_11675_ = v___x_11688_;
v___y_11676_ = v___x_11693_;
goto v___jp_11672_;
}
}
}
}
else
{
v___y_11681_ = v___y_11686_;
v___y_11682_ = v___x_11688_;
v___y_11683_ = v___x_11688_;
goto v___jp_11680_;
}
}
}
}

LEAN_EXPORT uint64_t orb_stream_open_tail_cap_step(uint32_t v_prevLen_11736_, uint32_t v_prevCommit_11737_, uint32_t v_prevCheckpoint_11738_, uint32_t v_newLen_11739_, uint32_t v_rawCommit_11740_, uint32_t v_maxOpenTailBytes_11741_, uint8_t v_openFenceActive_11742_){
_start:
{
uint64_t v___y_11744_; uint32_t v___y_11745_; uint32_t v___y_11746_; uint8_t v___x_11751_; uint8_t v_validFlags_11752_; uint32_t v___x_11753_; uint32_t v___y_11755_; uint64_t v___y_11756_; uint8_t v___y_11757_; uint32_t v___y_11758_; uint32_t v___y_11759_; uint32_t v___y_11762_; uint64_t v___y_11763_; uint8_t v___y_11764_; uint32_t v___y_11765_; uint8_t v___y_11766_; uint32_t v___y_11770_; uint64_t v___y_11771_; uint32_t v___y_11772_; uint8_t v___y_11773_; uint32_t v___y_11780_; uint64_t v___y_11781_; uint32_t v___y_11782_; uint8_t v___y_11783_; uint32_t v___y_11785_; uint32_t v___y_11786_; uint8_t v_validCap_11802_; uint8_t v___y_11804_; uint32_t v___y_11805_; uint32_t v___y_11806_; uint8_t v___y_11810_; uint32_t v___y_11811_; uint32_t v___y_11812_; uint8_t v___y_11816_; uint32_t v___y_11817_; uint32_t v___y_11818_; uint32_t v___y_11819_; uint8_t v___y_11822_; uint32_t v___y_11823_; uint32_t v___y_11824_; uint8_t v___y_11828_; uint32_t v___y_11829_; uint8_t v___y_11832_; uint32_t v___y_11833_; uint8_t v___y_11836_; uint8_t v___x_11838_;
v___x_11751_ = 1;
v_validFlags_11752_ = lean_uint8_dec_le(v_openFenceActive_11742_, v___x_11751_);
v___x_11753_ = 0;
v_validCap_11802_ = lean_uint32_dec_lt(v___x_11753_, v_maxOpenTailBytes_11741_);
v___x_11838_ = lean_uint32_dec_le(v_prevCommit_11737_, v_prevCheckpoint_11738_);
if (v___x_11838_ == 0)
{
v___y_11836_ = v___x_11838_;
goto v___jp_11835_;
}
else
{
uint8_t v___x_11839_;
v___x_11839_ = lean_uint32_dec_le(v_prevCheckpoint_11738_, v_prevLen_11736_);
if (v___x_11839_ == 0)
{
v___y_11836_ = v___x_11839_;
goto v___jp_11835_;
}
else
{
uint8_t v___x_11840_;
v___x_11840_ = lean_uint32_dec_le(v_prevLen_11736_, v_newLen_11739_);
v___y_11836_ = v___x_11840_;
goto v___jp_11835_;
}
}
v___jp_11743_:
{
uint64_t v___x_11747_; uint64_t v___x_11748_; uint64_t v___x_11749_; uint64_t v___x_11750_;
v___x_11747_ = lean_uint32_to_uint64(v___y_11745_);
v___x_11748_ = lean_uint32_to_uint64(v___y_11746_);
v___x_11749_ = lean_uint64_shift_left(v___x_11748_, v___y_11744_);
v___x_11750_ = lean_uint64_lor(v___x_11747_, v___x_11749_);
return v___x_11750_;
}
v___jp_11754_:
{
if (v___y_11757_ == 0)
{
v___y_11744_ = v___y_11756_;
v___y_11745_ = v___x_11753_;
v___y_11746_ = v_prevCheckpoint_11738_;
goto v___jp_11743_;
}
else
{
uint32_t v___x_11760_;
v___x_11760_ = lean_uint32_lor(v___y_11758_, v___y_11759_);
v___y_11744_ = v___y_11756_;
v___y_11745_ = v___x_11760_;
v___y_11746_ = v___y_11755_;
goto v___jp_11743_;
}
}
v___jp_11761_:
{
uint8_t v___x_11767_;
v___x_11767_ = lean_uint8_dec_eq(v_openFenceActive_11742_, v___x_11751_);
if (v___x_11767_ == 0)
{
v___y_11755_ = v___y_11762_;
v___y_11756_ = v___y_11763_;
v___y_11757_ = v___y_11764_;
v___y_11758_ = v___y_11765_;
v___y_11759_ = v___x_11753_;
goto v___jp_11754_;
}
else
{
if (v___y_11766_ == 0)
{
v___y_11755_ = v___y_11762_;
v___y_11756_ = v___y_11763_;
v___y_11757_ = v___y_11764_;
v___y_11758_ = v___y_11765_;
v___y_11759_ = v___x_11753_;
goto v___jp_11754_;
}
else
{
uint32_t v___x_11768_;
v___x_11768_ = 1024;
v___y_11755_ = v___y_11762_;
v___y_11756_ = v___y_11763_;
v___y_11757_ = v___y_11764_;
v___y_11758_ = v___y_11765_;
v___y_11759_ = v___x_11768_;
goto v___jp_11754_;
}
}
}
v___jp_11769_:
{
uint32_t v___x_11774_; uint32_t v___x_11775_; uint8_t v___x_11776_;
v___x_11774_ = 512;
v___x_11775_ = lean_uint32_land(v___y_11772_, v___x_11774_);
v___x_11776_ = lean_uint32_dec_eq(v___x_11775_, v___x_11753_);
if (v___x_11776_ == 0)
{
uint8_t v___x_11777_;
v___x_11777_ = 1;
v___y_11762_ = v___y_11770_;
v___y_11763_ = v___y_11771_;
v___y_11764_ = v___y_11773_;
v___y_11765_ = v___y_11772_;
v___y_11766_ = v___x_11777_;
goto v___jp_11761_;
}
else
{
uint8_t v___x_11778_;
v___x_11778_ = 0;
v___y_11762_ = v___y_11770_;
v___y_11763_ = v___y_11771_;
v___y_11764_ = v___y_11773_;
v___y_11765_ = v___y_11772_;
v___y_11766_ = v___x_11778_;
goto v___jp_11761_;
}
}
v___jp_11779_:
{
if (v_validFlags_11752_ == 0)
{
v___y_11770_ = v___y_11780_;
v___y_11771_ = v___y_11781_;
v___y_11772_ = v___y_11782_;
v___y_11773_ = v_validFlags_11752_;
goto v___jp_11769_;
}
else
{
v___y_11770_ = v___y_11780_;
v___y_11771_ = v___y_11781_;
v___y_11772_ = v___y_11782_;
v___y_11773_ = v___y_11783_;
goto v___jp_11769_;
}
}
v___jp_11784_:
{
uint64_t v___x_11787_; uint64_t v___x_11788_; uint64_t v___x_11789_; uint64_t v___x_11790_; uint64_t v___x_11791_; uint64_t v___x_11792_; uint64_t v___x_11793_; uint32_t v_baseLo_11794_; uint64_t v___x_11795_; uint32_t v_nextCheckpoint_11796_; uint32_t v___x_11797_; uint32_t v___x_11798_; uint8_t v___x_11799_;
v___x_11787_ = lean_uint32_to_uint64(v___y_11785_);
v___x_11788_ = lean_uint32_to_uint64(v___y_11786_);
v___x_11789_ = 32ULL;
v___x_11790_ = lean_uint64_shift_left(v___x_11788_, v___x_11789_);
v___x_11791_ = lean_uint64_lor(v___x_11787_, v___x_11790_);
v___x_11792_ = 4294967295ULL;
v___x_11793_ = lean_uint64_land(v___x_11791_, v___x_11792_);
v_baseLo_11794_ = lean_uint64_to_uint32(v___x_11793_);
v___x_11795_ = lean_uint64_shift_right(v___x_11791_, v___x_11789_);
v_nextCheckpoint_11796_ = lean_uint64_to_uint32(v___x_11795_);
v___x_11797_ = 256;
v___x_11798_ = lean_uint32_land(v_baseLo_11794_, v___x_11797_);
v___x_11799_ = lean_uint32_dec_eq(v___x_11798_, v___x_11753_);
if (v___x_11799_ == 0)
{
uint8_t v___x_11800_;
v___x_11800_ = 1;
v___y_11780_ = v_nextCheckpoint_11796_;
v___y_11781_ = v___x_11789_;
v___y_11782_ = v_baseLo_11794_;
v___y_11783_ = v___x_11800_;
goto v___jp_11779_;
}
else
{
uint8_t v___x_11801_;
v___x_11801_ = 0;
v___y_11780_ = v_nextCheckpoint_11796_;
v___y_11781_ = v___x_11789_;
v___y_11782_ = v_baseLo_11794_;
v___y_11783_ = v___x_11801_;
goto v___jp_11779_;
}
}
v___jp_11803_:
{
if (v_validCap_11802_ == 0)
{
v___y_11785_ = v___x_11753_;
v___y_11786_ = v_prevCheckpoint_11738_;
goto v___jp_11784_;
}
else
{
if (v___y_11804_ == 0)
{
v___y_11785_ = v___x_11753_;
v___y_11786_ = v_prevCheckpoint_11738_;
goto v___jp_11784_;
}
else
{
uint32_t v___x_11807_; uint32_t v___x_11808_;
v___x_11807_ = 257;
v___x_11808_ = lean_uint32_lor(v___x_11807_, v___y_11806_);
v___y_11785_ = v___x_11808_;
v___y_11786_ = v___y_11805_;
goto v___jp_11784_;
}
}
}
v___jp_11809_:
{
uint8_t v___x_11813_;
v___x_11813_ = lean_uint32_dec_lt(v___y_11811_, v___y_11812_);
if (v___x_11813_ == 0)
{
v___y_11804_ = v___y_11810_;
v___y_11805_ = v___y_11812_;
v___y_11806_ = v___x_11753_;
goto v___jp_11803_;
}
else
{
uint32_t v___x_11814_;
v___x_11814_ = 512;
v___y_11804_ = v___y_11810_;
v___y_11805_ = v___y_11812_;
v___y_11806_ = v___x_11814_;
goto v___jp_11803_;
}
}
v___jp_11815_:
{
uint8_t v___x_11820_;
v___x_11820_ = lean_uint32_dec_le(v___y_11817_, v___y_11819_);
if (v___x_11820_ == 0)
{
v___y_11810_ = v___y_11816_;
v___y_11811_ = v___y_11818_;
v___y_11812_ = v___y_11817_;
goto v___jp_11809_;
}
else
{
v___y_11810_ = v___y_11816_;
v___y_11811_ = v___y_11818_;
v___y_11812_ = v___y_11819_;
goto v___jp_11809_;
}
}
v___jp_11821_:
{
uint8_t v___x_11825_;
v___x_11825_ = lean_uint32_dec_le(v_maxOpenTailBytes_11741_, v_newLen_11739_);
if (v___x_11825_ == 0)
{
v___y_11816_ = v___y_11822_;
v___y_11817_ = v___y_11824_;
v___y_11818_ = v___y_11823_;
v___y_11819_ = v___x_11753_;
goto v___jp_11815_;
}
else
{
uint32_t v___x_11826_;
v___x_11826_ = lean_uint32_sub(v_newLen_11739_, v_maxOpenTailBytes_11741_);
v___y_11816_ = v___y_11822_;
v___y_11817_ = v___y_11824_;
v___y_11818_ = v___y_11823_;
v___y_11819_ = v___x_11826_;
goto v___jp_11815_;
}
}
v___jp_11827_:
{
uint8_t v___x_11830_;
v___x_11830_ = lean_uint32_dec_le(v_prevCheckpoint_11738_, v___y_11829_);
if (v___x_11830_ == 0)
{
v___y_11822_ = v___y_11828_;
v___y_11823_ = v___y_11829_;
v___y_11824_ = v_prevCheckpoint_11738_;
goto v___jp_11821_;
}
else
{
v___y_11822_ = v___y_11828_;
v___y_11823_ = v___y_11829_;
v___y_11824_ = v___y_11829_;
goto v___jp_11821_;
}
}
v___jp_11831_:
{
uint8_t v___x_11834_;
v___x_11834_ = lean_uint32_dec_le(v_prevCommit_11737_, v___y_11833_);
if (v___x_11834_ == 0)
{
v___y_11828_ = v___y_11832_;
v___y_11829_ = v_prevCommit_11737_;
goto v___jp_11827_;
}
else
{
v___y_11828_ = v___y_11832_;
v___y_11829_ = v___y_11833_;
goto v___jp_11827_;
}
}
v___jp_11835_:
{
uint8_t v___x_11837_;
v___x_11837_ = lean_uint32_dec_le(v_rawCommit_11740_, v_newLen_11739_);
if (v___x_11837_ == 0)
{
v___y_11832_ = v___y_11836_;
v___y_11833_ = v_newLen_11739_;
goto v___jp_11831_;
}
else
{
v___y_11832_ = v___y_11836_;
v___y_11833_ = v_rawCommit_11740_;
goto v___jp_11831_;
}
}
}
}

LEAN_EXPORT uint64_t orb_rtt_ewma_step(uint32_t v_srttMs_11857_, uint32_t v_rttVarMs_11858_, uint32_t v_sampleMs_11859_){
_start:
{
uint32_t v___y_11861_; uint32_t v___y_11862_; uint32_t v___y_11869_; uint32_t v___y_11870_; uint64_t v___y_11877_; uint64_t v___y_11878_; uint32_t v___y_11879_; uint64_t v___y_11880_; uint32_t v___y_11881_; uint64_t v___y_11893_; uint64_t v___y_11894_; uint32_t v___y_11895_; uint64_t v___y_11896_; uint64_t v___y_11897_; uint32_t v___y_11910_; uint64_t v___y_11911_; uint32_t v___y_11912_; uint64_t v___y_11913_; uint32_t v___y_11919_; uint32_t v___y_11920_; uint64_t v___y_11921_; uint32_t v___x_11925_; uint32_t v___y_11927_; uint8_t v___x_11937_;
v___x_11925_ = 0;
v___x_11937_ = lean_uint32_dec_eq(v_sampleMs_11859_, v___x_11925_);
if (v___x_11937_ == 0)
{
uint32_t v___x_11938_; uint8_t v___x_11939_;
v___x_11938_ = 60000;
v___x_11939_ = lean_uint32_dec_lt(v___x_11938_, v_sampleMs_11859_);
if (v___x_11939_ == 0)
{
v___y_11927_ = v_sampleMs_11859_;
goto v___jp_11926_;
}
else
{
v___y_11927_ = v___x_11938_;
goto v___jp_11926_;
}
}
else
{
uint32_t v___x_11940_;
v___x_11940_ = 1;
v___y_11927_ = v___x_11940_;
goto v___jp_11926_;
}
v___jp_11860_:
{
uint64_t v___x_11863_; uint64_t v___x_11864_; uint64_t v___x_11865_; uint64_t v___x_11866_; uint64_t v___x_11867_;
v___x_11863_ = lean_uint32_to_uint64(v___y_11861_);
v___x_11864_ = lean_uint32_to_uint64(v___y_11862_);
v___x_11865_ = 32ULL;
v___x_11866_ = lean_uint64_shift_left(v___x_11864_, v___x_11865_);
v___x_11867_ = lean_uint64_lor(v___x_11863_, v___x_11866_);
return v___x_11867_;
}
v___jp_11868_:
{
uint64_t v___x_11871_; uint64_t v___x_11872_; uint64_t v___x_11873_; uint64_t v___x_11874_; uint64_t v___x_11875_;
v___x_11871_ = lean_uint32_to_uint64(v___y_11870_);
v___x_11872_ = lean_uint32_to_uint64(v___y_11869_);
v___x_11873_ = 32ULL;
v___x_11874_ = lean_uint64_shift_left(v___x_11872_, v___x_11873_);
v___x_11875_ = lean_uint64_lor(v___x_11871_, v___x_11874_);
return v___x_11875_;
}
v___jp_11876_:
{
uint64_t v___x_11882_; uint64_t v___x_11883_; uint64_t v___x_11884_; uint64_t v_rawSrtt_11885_; uint64_t v___x_11886_; uint8_t v___x_11887_;
v___x_11882_ = 7ULL;
v___x_11883_ = lean_uint64_mul(v___x_11882_, v___y_11878_);
v___x_11884_ = lean_uint64_add(v___x_11883_, v___y_11880_);
v_rawSrtt_11885_ = lean_uint64_shift_right(v___x_11884_, v___y_11877_);
v___x_11886_ = 1ULL;
v___x_11887_ = lean_uint64_dec_lt(v_rawSrtt_11885_, v___x_11886_);
if (v___x_11887_ == 0)
{
uint64_t v___x_11888_; uint8_t v___x_11889_;
v___x_11888_ = 60000ULL;
v___x_11889_ = lean_uint64_dec_lt(v___x_11888_, v_rawSrtt_11885_);
if (v___x_11889_ == 0)
{
uint32_t v___x_11890_;
v___x_11890_ = lean_uint64_to_uint32(v_rawSrtt_11885_);
v___y_11869_ = v___y_11881_;
v___y_11870_ = v___x_11890_;
goto v___jp_11868_;
}
else
{
v___y_11869_ = v___y_11881_;
v___y_11870_ = v___y_11879_;
goto v___jp_11868_;
}
}
else
{
uint32_t v___x_11891_;
v___x_11891_ = 1;
v___y_11869_ = v___y_11881_;
v___y_11870_ = v___x_11891_;
goto v___jp_11868_;
}
}
v___jp_11892_:
{
uint64_t v___x_11898_; uint64_t v___x_11899_; uint64_t v___x_11900_; uint64_t v___x_11901_; uint64_t v_rawVar_11902_; uint64_t v___x_11903_; uint8_t v___x_11904_;
v___x_11898_ = 3ULL;
v___x_11899_ = lean_uint64_mul(v___x_11898_, v___y_11893_);
v___x_11900_ = lean_uint64_add(v___x_11899_, v___y_11897_);
v___x_11901_ = 2ULL;
v_rawVar_11902_ = lean_uint64_shift_right(v___x_11900_, v___x_11901_);
v___x_11903_ = 10ULL;
v___x_11904_ = lean_uint64_dec_lt(v_rawVar_11902_, v___x_11903_);
if (v___x_11904_ == 0)
{
uint64_t v___x_11905_; uint8_t v___x_11906_;
v___x_11905_ = 60000ULL;
v___x_11906_ = lean_uint64_dec_lt(v___x_11905_, v_rawVar_11902_);
if (v___x_11906_ == 0)
{
uint32_t v___x_11907_;
v___x_11907_ = lean_uint64_to_uint32(v_rawVar_11902_);
v___y_11877_ = v___x_11898_;
v___y_11878_ = v___y_11894_;
v___y_11879_ = v___y_11895_;
v___y_11880_ = v___y_11896_;
v___y_11881_ = v___x_11907_;
goto v___jp_11876_;
}
else
{
v___y_11877_ = v___x_11898_;
v___y_11878_ = v___y_11894_;
v___y_11879_ = v___y_11895_;
v___y_11880_ = v___y_11896_;
v___y_11881_ = v___y_11895_;
goto v___jp_11876_;
}
}
else
{
uint32_t v___x_11908_;
v___x_11908_ = 10;
v___y_11877_ = v___x_11898_;
v___y_11878_ = v___y_11894_;
v___y_11879_ = v___y_11895_;
v___y_11880_ = v___y_11896_;
v___y_11881_ = v___x_11908_;
goto v___jp_11876_;
}
}
v___jp_11909_:
{
uint64_t v_sample64_11914_; uint8_t v___x_11915_;
v_sample64_11914_ = lean_uint32_to_uint64(v___y_11910_);
v___x_11915_ = lean_uint64_dec_le(v_sample64_11914_, v___y_11911_);
if (v___x_11915_ == 0)
{
uint64_t v___x_11916_;
v___x_11916_ = lean_uint64_sub(v_sample64_11914_, v___y_11911_);
v___y_11893_ = v___y_11913_;
v___y_11894_ = v___y_11911_;
v___y_11895_ = v___y_11912_;
v___y_11896_ = v_sample64_11914_;
v___y_11897_ = v___x_11916_;
goto v___jp_11892_;
}
else
{
uint64_t v___x_11917_;
v___x_11917_ = lean_uint64_sub(v___y_11911_, v_sample64_11914_);
v___y_11893_ = v___y_11913_;
v___y_11894_ = v___y_11911_;
v___y_11895_ = v___y_11912_;
v___y_11896_ = v_sample64_11914_;
v___y_11897_ = v___x_11917_;
goto v___jp_11892_;
}
}
v___jp_11918_:
{
uint8_t v___x_11922_;
v___x_11922_ = lean_uint32_dec_lt(v___y_11920_, v_rttVarMs_11858_);
if (v___x_11922_ == 0)
{
uint64_t v___x_11923_;
v___x_11923_ = lean_uint32_to_uint64(v_rttVarMs_11858_);
v___y_11910_ = v___y_11919_;
v___y_11911_ = v___y_11921_;
v___y_11912_ = v___y_11920_;
v___y_11913_ = v___x_11923_;
goto v___jp_11909_;
}
else
{
uint64_t v___x_11924_;
v___x_11924_ = 60000ULL;
v___y_11910_ = v___y_11919_;
v___y_11911_ = v___y_11921_;
v___y_11912_ = v___y_11920_;
v___y_11913_ = v___x_11924_;
goto v___jp_11909_;
}
}
v___jp_11926_:
{
uint8_t v___x_11928_;
v___x_11928_ = lean_uint32_dec_eq(v_srttMs_11857_, v___x_11925_);
if (v___x_11928_ == 0)
{
uint32_t v___x_11929_; uint8_t v___x_11930_;
v___x_11929_ = 60000;
v___x_11930_ = lean_uint32_dec_lt(v___x_11929_, v_srttMs_11857_);
if (v___x_11930_ == 0)
{
uint64_t v___x_11931_;
v___x_11931_ = lean_uint32_to_uint64(v_srttMs_11857_);
v___y_11919_ = v___y_11927_;
v___y_11920_ = v___x_11929_;
v___y_11921_ = v___x_11931_;
goto v___jp_11918_;
}
else
{
uint64_t v___x_11932_;
v___x_11932_ = 60000ULL;
v___y_11919_ = v___y_11927_;
v___y_11920_ = v___x_11929_;
v___y_11921_ = v___x_11932_;
goto v___jp_11918_;
}
}
else
{
uint32_t v___x_11933_; uint32_t v_halfSample_11934_; uint32_t v___x_11935_; uint8_t v___x_11936_;
v___x_11933_ = 1;
v_halfSample_11934_ = lean_uint32_shift_right(v___y_11927_, v___x_11933_);
v___x_11935_ = 50;
v___x_11936_ = lean_uint32_dec_lt(v_halfSample_11934_, v___x_11935_);
if (v___x_11936_ == 0)
{
v___y_11861_ = v___y_11927_;
v___y_11862_ = v_halfSample_11934_;
goto v___jp_11860_;
}
else
{
v___y_11861_ = v___y_11927_;
v___y_11862_ = v___x_11935_;
goto v___jp_11860_;
}
}
}
}
}

LEAN_EXPORT uint64_t orb_client_link_budget_step(uint32_t v_srttMs_11949_, uint32_t v_rttVarMs_11950_, uint32_t v_consecutiveFailures_11951_, uint8_t v_isConstrained_11952_, uint32_t v_p0InFlight_11953_){
_start:
{
uint32_t v___y_11955_; uint32_t v___y_11956_; uint32_t v___y_11957_; uint32_t v___y_11958_; uint32_t v___y_11959_; uint32_t v___y_11974_; uint32_t v___y_11975_; uint32_t v___y_11976_; uint32_t v___y_11977_; uint64_t v___y_11978_; uint64_t v___y_11987_; uint64_t v___y_11988_; uint32_t v___y_11989_; uint8_t v___y_11990_; uint32_t v___y_11991_; uint32_t v___y_11992_; uint32_t v___y_11993_; uint64_t v___y_12001_; uint64_t v___y_12002_; uint32_t v___y_12003_; uint8_t v___y_12004_; uint32_t v___y_12005_; uint32_t v___y_12006_; uint64_t v___y_12007_; uint64_t v___y_12008_; uint64_t v___y_12016_; uint64_t v___y_12017_; uint32_t v___y_12018_; uint8_t v___y_12019_; uint32_t v___y_12020_; uint64_t v___y_12021_; uint32_t v___y_12022_; uint64_t v___y_12029_; uint64_t v___y_12030_; uint64_t v___y_12031_; uint32_t v___y_12032_; uint8_t v___y_12033_; uint32_t v___y_12034_; uint64_t v___y_12035_; uint64_t v___y_12047_; uint64_t v___y_12048_; uint32_t v___y_12049_; uint32_t v___y_12050_; uint64_t v___y_12051_; uint64_t v___y_12061_; uint32_t v___y_12062_; uint32_t v___y_12063_; uint64_t v___y_12064_; uint32_t v___y_12070_; uint32_t v___y_12071_; uint32_t v___y_12072_; uint64_t v___y_12073_; uint32_t v___y_12078_; uint32_t v___y_12079_; uint8_t v___y_12085_; uint8_t v___y_12086_; uint32_t v___y_12087_; uint8_t v___y_12093_; uint32_t v___x_12096_; uint8_t v___x_12097_;
v___x_12096_ = 1200;
v___x_12097_ = lean_uint32_dec_lt(v___x_12096_, v_srttMs_11949_);
if (v___x_12097_ == 0)
{
uint32_t v___x_12098_; uint8_t v___x_12099_;
v___x_12098_ = 0;
v___x_12099_ = lean_uint32_dec_lt(v___x_12098_, v_consecutiveFailures_11951_);
if (v___x_12099_ == 0)
{
uint8_t v___x_12100_; uint8_t v___x_12101_;
v___x_12100_ = 0;
v___x_12101_ = lean_uint8_dec_eq(v_isConstrained_11952_, v___x_12100_);
if (v___x_12101_ == 0)
{
uint8_t v___x_12102_;
v___x_12102_ = 1;
v___y_12093_ = v___x_12102_;
goto v___jp_12092_;
}
else
{
uint32_t v___x_12103_; uint8_t v___x_12104_;
v___x_12103_ = 400;
v___x_12104_ = lean_uint32_dec_lt(v___x_12103_, v_srttMs_11949_);
if (v___x_12104_ == 0)
{
uint32_t v___x_12105_;
v___x_12105_ = 6;
v___y_12085_ = v___x_12099_;
v___y_12086_ = v___x_12104_;
v___y_12087_ = v___x_12105_;
goto v___jp_12084_;
}
else
{
uint32_t v___x_12106_;
v___x_12106_ = 3;
v___y_12085_ = v___x_12099_;
v___y_12086_ = v___x_12104_;
v___y_12087_ = v___x_12106_;
goto v___jp_12084_;
}
}
}
else
{
v___y_12093_ = v___x_12099_;
goto v___jp_12092_;
}
}
else
{
v___y_12093_ = v___x_12097_;
goto v___jp_12092_;
}
v___jp_11954_:
{
uint32_t v___x_11960_; uint32_t v___x_11961_; uint32_t v___x_11962_; uint32_t v___x_11963_; uint32_t v___x_11964_; uint32_t v_lo32_11965_; uint32_t v___x_11966_; uint32_t v_hi32_11967_; uint64_t v___x_11968_; uint64_t v___x_11969_; uint64_t v___x_11970_; uint64_t v___x_11971_; uint64_t v___x_11972_;
v___x_11960_ = 8;
v___x_11961_ = lean_uint32_shift_left(v___y_11957_, v___x_11960_);
v___x_11962_ = lean_uint32_lor(v___y_11955_, v___x_11961_);
v___x_11963_ = 16;
v___x_11964_ = lean_uint32_shift_left(v___y_11958_, v___x_11963_);
v_lo32_11965_ = lean_uint32_lor(v___x_11962_, v___x_11964_);
v___x_11966_ = lean_uint32_shift_left(v___y_11959_, v___x_11963_);
v_hi32_11967_ = lean_uint32_lor(v___y_11956_, v___x_11966_);
v___x_11968_ = lean_uint32_to_uint64(v_lo32_11965_);
v___x_11969_ = lean_uint32_to_uint64(v_hi32_11967_);
v___x_11970_ = 32ULL;
v___x_11971_ = lean_uint64_shift_left(v___x_11969_, v___x_11970_);
v___x_11972_ = lean_uint64_lor(v___x_11968_, v___x_11971_);
return v___x_11972_;
}
v___jp_11973_:
{
uint64_t v___x_11979_; uint8_t v___x_11980_;
v___x_11979_ = 6000ULL;
v___x_11980_ = lean_uint64_dec_lt(v___y_11978_, v___x_11979_);
if (v___x_11980_ == 0)
{
uint64_t v___x_11981_; uint8_t v___x_11982_;
v___x_11981_ = 15000ULL;
v___x_11982_ = lean_uint64_dec_lt(v___x_11981_, v___y_11978_);
if (v___x_11982_ == 0)
{
uint32_t v___x_11983_;
v___x_11983_ = lean_uint64_to_uint32(v___y_11978_);
v___y_11955_ = v___y_11974_;
v___y_11956_ = v___y_11975_;
v___y_11957_ = v___y_11976_;
v___y_11958_ = v___y_11977_;
v___y_11959_ = v___x_11983_;
goto v___jp_11954_;
}
else
{
uint32_t v___x_11984_;
v___x_11984_ = 15000;
v___y_11955_ = v___y_11974_;
v___y_11956_ = v___y_11975_;
v___y_11957_ = v___y_11976_;
v___y_11958_ = v___y_11977_;
v___y_11959_ = v___x_11984_;
goto v___jp_11954_;
}
}
else
{
uint32_t v___x_11985_;
v___x_11985_ = 6000;
v___y_11955_ = v___y_11974_;
v___y_11956_ = v___y_11975_;
v___y_11957_ = v___y_11976_;
v___y_11958_ = v___y_11977_;
v___y_11959_ = v___x_11985_;
goto v___jp_11954_;
}
}
v___jp_11986_:
{
if (v___y_11990_ == 0)
{
uint64_t v___x_11994_; uint64_t v___x_11995_; uint64_t v___x_11996_; uint64_t v___x_11997_; uint64_t v___x_11998_;
v___x_11994_ = 1ULL;
v___x_11995_ = lean_uint64_shift_left(v___y_11987_, v___x_11994_);
v___x_11996_ = lean_uint64_add(v___y_11988_, v___x_11995_);
v___x_11997_ = 2500ULL;
v___x_11998_ = lean_uint64_add(v___x_11996_, v___x_11997_);
v___y_11974_ = v___y_11989_;
v___y_11975_ = v___y_11993_;
v___y_11976_ = v___y_11991_;
v___y_11977_ = v___y_11992_;
v___y_11978_ = v___x_11998_;
goto v___jp_11973_;
}
else
{
uint64_t v___x_11999_;
v___x_11999_ = 6000ULL;
v___y_11974_ = v___y_11989_;
v___y_11975_ = v___y_11993_;
v___y_11976_ = v___y_11991_;
v___y_11977_ = v___y_11992_;
v___y_11978_ = v___x_11999_;
goto v___jp_11973_;
}
}
v___jp_12000_:
{
uint8_t v___x_12009_;
v___x_12009_ = lean_uint64_dec_lt(v___y_12008_, v___y_12007_);
if (v___x_12009_ == 0)
{
uint64_t v___x_12010_; uint8_t v___x_12011_;
v___x_12010_ = 25000ULL;
v___x_12011_ = lean_uint64_dec_lt(v___x_12010_, v___y_12008_);
if (v___x_12011_ == 0)
{
uint32_t v___x_12012_;
v___x_12012_ = lean_uint64_to_uint32(v___y_12008_);
v___y_11987_ = v___y_12001_;
v___y_11988_ = v___y_12002_;
v___y_11989_ = v___y_12003_;
v___y_11990_ = v___y_12004_;
v___y_11991_ = v___y_12005_;
v___y_11992_ = v___y_12006_;
v___y_11993_ = v___x_12012_;
goto v___jp_11986_;
}
else
{
uint32_t v___x_12013_;
v___x_12013_ = 25000;
v___y_11987_ = v___y_12001_;
v___y_11988_ = v___y_12002_;
v___y_11989_ = v___y_12003_;
v___y_11990_ = v___y_12004_;
v___y_11991_ = v___y_12005_;
v___y_11992_ = v___y_12006_;
v___y_11993_ = v___x_12013_;
goto v___jp_11986_;
}
}
else
{
uint32_t v___x_12014_;
v___x_12014_ = 8000;
v___y_11987_ = v___y_12001_;
v___y_11988_ = v___y_12002_;
v___y_11989_ = v___y_12003_;
v___y_11990_ = v___y_12004_;
v___y_11991_ = v___y_12005_;
v___y_11992_ = v___y_12006_;
v___y_11993_ = v___x_12014_;
goto v___jp_11986_;
}
}
v___jp_12015_:
{
if (v___y_12019_ == 0)
{
uint64_t v___x_12023_; uint64_t v___x_12024_; uint64_t v___x_12025_; uint64_t v___x_12026_; uint64_t v___x_12027_;
v___x_12023_ = 2ULL;
v___x_12024_ = lean_uint64_shift_left(v___y_12016_, v___x_12023_);
v___x_12025_ = lean_uint64_add(v___y_12017_, v___x_12024_);
v___x_12026_ = 3000ULL;
v___x_12027_ = lean_uint64_add(v___x_12025_, v___x_12026_);
v___y_12001_ = v___y_12016_;
v___y_12002_ = v___y_12017_;
v___y_12003_ = v___y_12018_;
v___y_12004_ = v___y_12019_;
v___y_12005_ = v___y_12020_;
v___y_12006_ = v___y_12022_;
v___y_12007_ = v___y_12021_;
v___y_12008_ = v___x_12027_;
goto v___jp_12000_;
}
else
{
v___y_12001_ = v___y_12016_;
v___y_12002_ = v___y_12017_;
v___y_12003_ = v___y_12018_;
v___y_12004_ = v___y_12019_;
v___y_12005_ = v___y_12020_;
v___y_12006_ = v___y_12022_;
v___y_12007_ = v___y_12021_;
v___y_12008_ = v___y_12021_;
goto v___jp_12000_;
}
}
v___jp_12028_:
{
uint64_t v___x_12036_; uint64_t v___x_12037_; uint64_t v_rawConn_12038_; uint64_t v___x_12039_; uint8_t v___x_12040_;
v___x_12036_ = 2000ULL;
v___x_12037_ = lean_uint64_mul(v___x_12036_, v___y_12029_);
v_rawConn_12038_ = lean_uint64_add(v___y_12035_, v___x_12037_);
v___x_12039_ = 8000ULL;
v___x_12040_ = lean_uint64_dec_lt(v_rawConn_12038_, v___x_12039_);
if (v___x_12040_ == 0)
{
uint64_t v___x_12041_; uint8_t v___x_12042_;
v___x_12041_ = 30000ULL;
v___x_12042_ = lean_uint64_dec_lt(v___x_12041_, v_rawConn_12038_);
if (v___x_12042_ == 0)
{
uint32_t v___x_12043_;
v___x_12043_ = lean_uint64_to_uint32(v_rawConn_12038_);
v___y_12016_ = v___y_12030_;
v___y_12017_ = v___y_12031_;
v___y_12018_ = v___y_12032_;
v___y_12019_ = v___y_12033_;
v___y_12020_ = v___y_12034_;
v___y_12021_ = v___x_12039_;
v___y_12022_ = v___x_12043_;
goto v___jp_12015_;
}
else
{
uint32_t v___x_12044_;
v___x_12044_ = 30000;
v___y_12016_ = v___y_12030_;
v___y_12017_ = v___y_12031_;
v___y_12018_ = v___y_12032_;
v___y_12019_ = v___y_12033_;
v___y_12020_ = v___y_12034_;
v___y_12021_ = v___x_12039_;
v___y_12022_ = v___x_12044_;
goto v___jp_12015_;
}
}
else
{
uint32_t v___x_12045_;
v___x_12045_ = 8000;
v___y_12016_ = v___y_12030_;
v___y_12017_ = v___y_12031_;
v___y_12018_ = v___y_12032_;
v___y_12019_ = v___y_12033_;
v___y_12020_ = v___y_12034_;
v___y_12021_ = v___x_12039_;
v___y_12022_ = v___x_12045_;
goto v___jp_12015_;
}
}
v___jp_12046_:
{
uint64_t v___x_12052_; uint8_t v___x_12053_;
v___x_12052_ = 0ULL;
v___x_12053_ = lean_uint64_dec_eq(v___y_12048_, v___x_12052_);
if (v___x_12053_ == 0)
{
uint64_t v___x_12054_; uint64_t v___x_12055_; uint64_t v___x_12056_; uint64_t v___x_12057_; uint64_t v___x_12058_;
v___x_12054_ = 2ULL;
v___x_12055_ = lean_uint64_shift_left(v___y_12047_, v___x_12054_);
v___x_12056_ = lean_uint64_add(v___y_12048_, v___x_12055_);
v___x_12057_ = 4000ULL;
v___x_12058_ = lean_uint64_add(v___x_12056_, v___x_12057_);
v___y_12029_ = v___y_12051_;
v___y_12030_ = v___y_12047_;
v___y_12031_ = v___y_12048_;
v___y_12032_ = v___y_12049_;
v___y_12033_ = v___x_12053_;
v___y_12034_ = v___y_12050_;
v___y_12035_ = v___x_12058_;
goto v___jp_12028_;
}
else
{
uint64_t v___x_12059_;
v___x_12059_ = 10000ULL;
v___y_12029_ = v___y_12051_;
v___y_12030_ = v___y_12047_;
v___y_12031_ = v___y_12048_;
v___y_12032_ = v___y_12049_;
v___y_12033_ = v___x_12053_;
v___y_12034_ = v___y_12050_;
v___y_12035_ = v___x_12059_;
goto v___jp_12028_;
}
}
v___jp_12060_:
{
uint32_t v___x_12065_; uint8_t v___x_12066_;
v___x_12065_ = 4;
v___x_12066_ = lean_uint32_dec_le(v___x_12065_, v_consecutiveFailures_11951_);
if (v___x_12066_ == 0)
{
uint64_t v___x_12067_;
v___x_12067_ = lean_uint32_to_uint64(v_consecutiveFailures_11951_);
v___y_12047_ = v___y_12064_;
v___y_12048_ = v___y_12061_;
v___y_12049_ = v___y_12062_;
v___y_12050_ = v___y_12063_;
v___y_12051_ = v___x_12067_;
goto v___jp_12046_;
}
else
{
uint64_t v___x_12068_;
v___x_12068_ = 4ULL;
v___y_12047_ = v___y_12064_;
v___y_12048_ = v___y_12061_;
v___y_12049_ = v___y_12062_;
v___y_12050_ = v___y_12063_;
v___y_12051_ = v___x_12068_;
goto v___jp_12046_;
}
}
v___jp_12069_:
{
uint8_t v___x_12074_;
v___x_12074_ = lean_uint32_dec_lt(v___y_12071_, v_rttVarMs_11950_);
if (v___x_12074_ == 0)
{
uint64_t v___x_12075_;
v___x_12075_ = lean_uint32_to_uint64(v_rttVarMs_11950_);
v___y_12061_ = v___y_12073_;
v___y_12062_ = v___y_12070_;
v___y_12063_ = v___y_12072_;
v___y_12064_ = v___x_12075_;
goto v___jp_12060_;
}
else
{
uint64_t v___x_12076_;
v___x_12076_ = 60000ULL;
v___y_12061_ = v___y_12073_;
v___y_12062_ = v___y_12070_;
v___y_12063_ = v___y_12072_;
v___y_12064_ = v___x_12076_;
goto v___jp_12060_;
}
}
v___jp_12077_:
{
uint32_t v___x_12080_; uint8_t v___x_12081_;
v___x_12080_ = 60000;
v___x_12081_ = lean_uint32_dec_lt(v___x_12080_, v_srttMs_11949_);
if (v___x_12081_ == 0)
{
uint64_t v___x_12082_;
v___x_12082_ = lean_uint32_to_uint64(v_srttMs_11949_);
v___y_12070_ = v___y_12078_;
v___y_12071_ = v___x_12080_;
v___y_12072_ = v___y_12079_;
v___y_12073_ = v___x_12082_;
goto v___jp_12069_;
}
else
{
uint64_t v___x_12083_;
v___x_12083_ = 60000ULL;
v___y_12070_ = v___y_12078_;
v___y_12071_ = v___x_12080_;
v___y_12072_ = v___y_12079_;
v___y_12073_ = v___x_12083_;
goto v___jp_12069_;
}
}
v___jp_12084_:
{
uint32_t v___x_12088_; uint8_t v___x_12089_;
v___x_12088_ = 0;
v___x_12089_ = lean_uint32_dec_lt(v___x_12088_, v_p0InFlight_11953_);
if (v___x_12089_ == 0)
{
if (v___y_12085_ == 0)
{
if (v___y_12086_ == 0)
{
uint32_t v___x_12090_;
v___x_12090_ = 4;
v___y_12078_ = v___y_12087_;
v___y_12079_ = v___x_12090_;
goto v___jp_12077_;
}
else
{
uint32_t v___x_12091_;
v___x_12091_ = 1;
v___y_12078_ = v___y_12087_;
v___y_12079_ = v___x_12091_;
goto v___jp_12077_;
}
}
else
{
v___y_12078_ = v___y_12087_;
v___y_12079_ = v___x_12088_;
goto v___jp_12077_;
}
}
else
{
v___y_12078_ = v___y_12087_;
v___y_12079_ = v___x_12088_;
goto v___jp_12077_;
}
}
v___jp_12092_:
{
uint8_t v___x_12094_; uint32_t v___x_12095_;
v___x_12094_ = 0;
v___x_12095_ = 2;
v___y_12085_ = v___y_12093_;
v___y_12086_ = v___x_12094_;
v___y_12087_ = v___x_12095_;
goto v___jp_12084_;
}
}
}

LEAN_EXPORT uint32_t orb_multiuser_rbac_step(uint8_t v_callerAuthed_12213_, uint8_t v_callerDisabled_12214_, uint8_t v_epochMatches_12215_, uint8_t v_callerRole_12216_, uint8_t v_opClass_12217_, uint8_t v_isOwner_12218_, uint8_t v_isSharedParticipant_12219_){
_start:
{
uint8_t v___x_12220_; uint8_t v___x_12221_;
v___x_12220_ = 1;
v___x_12221_ = lean_uint8_dec_eq(v_callerAuthed_12213_, v___x_12220_);
if (v___x_12221_ == 0)
{
uint32_t v___x_12222_;
v___x_12222_ = 131874;
return v___x_12222_;
}
else
{
uint8_t v___x_12223_;
v___x_12223_ = lean_uint8_dec_eq(v_epochMatches_12215_, v___x_12220_);
if (v___x_12223_ == 0)
{
uint32_t v___x_12224_;
v___x_12224_ = 131874;
return v___x_12224_;
}
else
{
uint8_t v___x_12225_; uint8_t v___x_12226_;
v___x_12225_ = 0;
v___x_12226_ = lean_uint8_dec_eq(v_callerDisabled_12214_, v___x_12225_);
if (v___x_12226_ == 0)
{
uint32_t v___x_12227_;
v___x_12227_ = 262950;
return v___x_12227_;
}
else
{
uint8_t v___x_12228_;
v___x_12228_ = lean_uint8_dec_lt(v___x_12220_, v_callerRole_12216_);
if (v___x_12228_ == 0)
{
uint8_t v___x_12229_;
v___x_12229_ = lean_uint8_dec_eq(v_opClass_12217_, v___x_12225_);
if (v___x_12229_ == 0)
{
uint8_t v___x_12230_;
v___x_12230_ = lean_uint8_dec_eq(v_opClass_12217_, v___x_12220_);
if (v___x_12230_ == 0)
{
uint8_t v___x_12231_; uint8_t v___x_12232_;
v___x_12231_ = 2;
v___x_12232_ = lean_uint8_dec_eq(v_opClass_12217_, v___x_12231_);
if (v___x_12232_ == 0)
{
uint8_t v___x_12233_; uint8_t v___x_12234_;
v___x_12233_ = 3;
v___x_12234_ = lean_uint8_dec_eq(v_opClass_12217_, v___x_12233_);
if (v___x_12234_ == 0)
{
uint8_t v___x_12235_; uint8_t v___x_12236_;
v___x_12235_ = 4;
v___x_12236_ = lean_uint8_dec_eq(v_opClass_12217_, v___x_12235_);
if (v___x_12236_ == 0)
{
uint32_t v___x_12237_;
v___x_12237_ = 787238;
return v___x_12237_;
}
else
{
uint8_t v___x_12238_;
v___x_12238_ = lean_uint8_dec_eq(v_isOwner_12218_, v___x_12220_);
if (v___x_12238_ == 0)
{
uint32_t v___x_12239_;
v___x_12239_ = 525096;
return v___x_12239_;
}
else
{
uint32_t v___x_12240_;
v___x_12240_ = 401;
return v___x_12240_;
}
}
}
else
{
uint8_t v___x_12241_;
v___x_12241_ = lean_uint8_dec_eq(v_isOwner_12218_, v___x_12220_);
if (v___x_12241_ == 0)
{
uint8_t v___x_12242_;
v___x_12242_ = lean_uint8_dec_eq(v_isSharedParticipant_12219_, v___x_12220_);
if (v___x_12242_ == 0)
{
uint32_t v___x_12243_;
v___x_12243_ = 525096;
return v___x_12243_;
}
else
{
uint32_t v___x_12244_;
v___x_12244_ = 656166;
return v___x_12244_;
}
}
else
{
uint32_t v___x_12245_;
v___x_12245_ = 401;
return v___x_12245_;
}
}
}
else
{
uint8_t v___x_12246_;
v___x_12246_ = lean_uint8_dec_eq(v_isOwner_12218_, v___x_12220_);
if (v___x_12246_ == 0)
{
uint8_t v___x_12247_;
v___x_12247_ = lean_uint8_dec_eq(v_isSharedParticipant_12219_, v___x_12220_);
if (v___x_12247_ == 0)
{
uint32_t v___x_12248_;
v___x_12248_ = 525096;
return v___x_12248_;
}
else
{
uint32_t v___x_12249_;
v___x_12249_ = 401;
return v___x_12249_;
}
}
else
{
uint32_t v___x_12250_;
v___x_12250_ = 401;
return v___x_12250_;
}
}
}
else
{
uint8_t v___x_12251_;
v___x_12251_ = lean_uint8_dec_eq(v_callerRole_12216_, v___x_12220_);
if (v___x_12251_ == 0)
{
uint32_t v___x_12252_;
v___x_12252_ = 394022;
return v___x_12252_;
}
else
{
uint32_t v___x_12253_;
v___x_12253_ = 401;
return v___x_12253_;
}
}
}
else
{
uint32_t v___x_12254_;
v___x_12254_ = 401;
return v___x_12254_;
}
}
else
{
uint32_t v___x_12255_;
v___x_12255_ = 787238;
return v___x_12255_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t orb_placement_role_admit(uint8_t v_callerRole_12272_, uint8_t v_targetKind_12273_, uint8_t v_nodeAdminOnly_12274_, uint8_t v_hasValidUnixUser_12275_){
_start:
{
uint8_t v___x_12276_; uint8_t v___x_12277_;
v___x_12276_ = 4;
v___x_12277_ = lean_uint8_dec_lt(v___x_12276_, v_targetKind_12273_);
if (v___x_12277_ == 0)
{
uint8_t v___x_12278_; uint8_t v___x_12279_;
v___x_12278_ = 1;
v___x_12279_ = lean_uint8_dec_eq(v_callerRole_12272_, v___x_12278_);
if (v___x_12279_ == 0)
{
uint8_t v___x_12280_; uint8_t v___x_12284_;
v___x_12280_ = 0;
v___x_12284_ = lean_uint8_dec_eq(v_callerRole_12272_, v___x_12280_);
if (v___x_12284_ == 0)
{
return v___x_12280_;
}
else
{
uint8_t v___x_12285_;
v___x_12285_ = lean_uint8_dec_eq(v_targetKind_12273_, v___x_12276_);
if (v___x_12285_ == 0)
{
uint8_t v___x_12286_; uint8_t v___x_12287_;
v___x_12286_ = 2;
v___x_12287_ = lean_uint8_dec_eq(v_targetKind_12273_, v___x_12286_);
if (v___x_12287_ == 0)
{
uint8_t v___x_12288_; uint8_t v___x_12289_;
v___x_12288_ = 3;
v___x_12289_ = lean_uint8_dec_eq(v_targetKind_12273_, v___x_12288_);
if (v___x_12289_ == 0)
{
return v___x_12280_;
}
else
{
goto v___jp_12281_;
}
}
else
{
goto v___jp_12281_;
}
}
else
{
return v___x_12278_;
}
}
v___jp_12281_:
{
uint8_t v___x_12282_;
v___x_12282_ = lean_uint8_dec_eq(v_nodeAdminOnly_12274_, v___x_12280_);
if (v___x_12282_ == 0)
{
return v___x_12280_;
}
else
{
uint8_t v___x_12283_;
v___x_12283_ = lean_uint8_dec_eq(v_hasValidUnixUser_12275_, v___x_12278_);
if (v___x_12283_ == 0)
{
return v___x_12280_;
}
else
{
return v___x_12278_;
}
}
}
}
else
{
return v___x_12278_;
}
}
else
{
uint8_t v___x_12290_;
v___x_12290_ = 0;
return v___x_12290_;
}
}
}

LEAN_EXPORT uint64_t orb_user_spend_cap_step(uint8_t v_globalCapActive_12301_, uint32_t v_globalSpentCents_12302_, uint32_t v_globalCapCents_12303_, uint8_t v_userCapActive_12304_, uint32_t v_userSpentCents_12305_, uint32_t v_userCapCents_12306_, uint32_t v_deltaCents_12307_){
_start:
{
uint64_t v___y_12309_; uint64_t v___y_12310_; uint64_t v___y_12311_; uint64_t v___y_12312_; uint8_t v___y_12313_; uint8_t v___y_12314_; uint8_t v___y_12315_; uint64_t v___y_12344_; uint64_t v___y_12345_; uint64_t v___y_12346_; uint8_t v___y_12347_; uint64_t v___y_12348_; uint8_t v___y_12349_; uint8_t v___y_12350_; uint64_t v___y_12356_; uint64_t v___y_12357_; uint64_t v___y_12358_; uint64_t v___y_12359_; uint8_t v___y_12360_; uint64_t v_maxLedger64_12366_; uint64_t v___x_12367_; uint64_t v___y_12369_; uint64_t v___y_12370_; uint64_t v___y_12371_; uint64_t v___y_12378_; uint8_t v___x_12381_;
v_maxLedger64_12366_ = 1073741823ULL;
v___x_12367_ = lean_uint32_to_uint64(v_globalSpentCents_12302_);
v___x_12381_ = lean_uint64_dec_le(v___x_12367_, v_maxLedger64_12366_);
if (v___x_12381_ == 0)
{
v___y_12378_ = v_maxLedger64_12366_;
goto v___jp_12377_;
}
else
{
v___y_12378_ = v___x_12367_;
goto v___jp_12377_;
}
v___jp_12308_:
{
if (v___y_12314_ == 0)
{
if (v___y_12315_ == 0)
{
if (v___y_12313_ == 0)
{
uint64_t v___x_12316_; uint64_t v___x_12317_; uint64_t v___x_12318_; uint64_t v___x_12319_; uint64_t v___x_12320_; uint64_t v___x_12321_; uint64_t v___x_12322_;
v___x_12316_ = 1ULL;
v___x_12317_ = 4ULL;
v___x_12318_ = lean_uint64_shift_left(v___y_12312_, v___x_12317_);
v___x_12319_ = lean_uint64_lor(v___x_12316_, v___x_12318_);
v___x_12320_ = 34ULL;
v___x_12321_ = lean_uint64_shift_left(v___y_12309_, v___x_12320_);
v___x_12322_ = lean_uint64_lor(v___x_12319_, v___x_12321_);
return v___x_12322_;
}
else
{
uint64_t v___x_12323_; uint64_t v___x_12324_; uint64_t v___x_12325_; uint64_t v___x_12326_; uint64_t v___x_12327_; uint64_t v___x_12328_; uint64_t v___x_12329_;
v___x_12323_ = 6ULL;
v___x_12324_ = 4ULL;
v___x_12325_ = lean_uint64_shift_left(v___y_12311_, v___x_12324_);
v___x_12326_ = lean_uint64_lor(v___x_12323_, v___x_12325_);
v___x_12327_ = 34ULL;
v___x_12328_ = lean_uint64_shift_left(v___y_12310_, v___x_12327_);
v___x_12329_ = lean_uint64_lor(v___x_12326_, v___x_12328_);
return v___x_12329_;
}
}
else
{
uint64_t v___x_12330_; uint64_t v___x_12331_; uint64_t v___x_12332_; uint64_t v___x_12333_; uint64_t v___x_12334_; uint64_t v___x_12335_;
v___x_12330_ = 4ULL;
v___x_12331_ = lean_uint64_shift_left(v___y_12311_, v___x_12330_);
v___x_12332_ = lean_uint64_lor(v___x_12330_, v___x_12331_);
v___x_12333_ = 34ULL;
v___x_12334_ = lean_uint64_shift_left(v___y_12310_, v___x_12333_);
v___x_12335_ = lean_uint64_lor(v___x_12332_, v___x_12334_);
return v___x_12335_;
}
}
else
{
uint64_t v___x_12336_; uint64_t v___x_12337_; uint64_t v___x_12338_; uint64_t v___x_12339_; uint64_t v___x_12340_; uint64_t v___x_12341_; uint64_t v___x_12342_;
v___x_12336_ = 2ULL;
v___x_12337_ = 4ULL;
v___x_12338_ = lean_uint64_shift_left(v___y_12311_, v___x_12337_);
v___x_12339_ = lean_uint64_lor(v___x_12336_, v___x_12338_);
v___x_12340_ = 34ULL;
v___x_12341_ = lean_uint64_shift_left(v___y_12310_, v___x_12340_);
v___x_12342_ = lean_uint64_lor(v___x_12339_, v___x_12341_);
return v___x_12342_;
}
}
v___jp_12343_:
{
uint8_t v___x_12351_;
v___x_12351_ = lean_uint8_dec_eq(v_userCapActive_12304_, v___y_12349_);
if (v___x_12351_ == 0)
{
uint64_t v___x_12352_; uint8_t v___x_12353_;
v___x_12352_ = lean_uint32_to_uint64(v_userCapCents_12306_);
v___x_12353_ = lean_uint64_dec_lt(v___x_12352_, v___y_12344_);
v___y_12309_ = v___y_12344_;
v___y_12310_ = v___y_12346_;
v___y_12311_ = v___y_12345_;
v___y_12312_ = v___y_12348_;
v___y_12313_ = v___y_12347_;
v___y_12314_ = v___y_12350_;
v___y_12315_ = v___x_12353_;
goto v___jp_12308_;
}
else
{
uint8_t v___x_12354_;
v___x_12354_ = 0;
v___y_12309_ = v___y_12344_;
v___y_12310_ = v___y_12346_;
v___y_12311_ = v___y_12345_;
v___y_12312_ = v___y_12348_;
v___y_12313_ = v___y_12347_;
v___y_12314_ = v___y_12350_;
v___y_12315_ = v___x_12354_;
goto v___jp_12308_;
}
}
v___jp_12355_:
{
uint8_t v___x_12361_; uint8_t v___x_12362_;
v___x_12361_ = 0;
v___x_12362_ = lean_uint8_dec_eq(v_globalCapActive_12301_, v___x_12361_);
if (v___x_12362_ == 0)
{
uint64_t v___x_12363_; uint8_t v___x_12364_;
v___x_12363_ = lean_uint32_to_uint64(v_globalCapCents_12303_);
v___x_12364_ = lean_uint64_dec_lt(v___x_12363_, v___y_12359_);
v___y_12344_ = v___y_12356_;
v___y_12345_ = v___y_12358_;
v___y_12346_ = v___y_12357_;
v___y_12347_ = v___y_12360_;
v___y_12348_ = v___y_12359_;
v___y_12349_ = v___x_12361_;
v___y_12350_ = v___x_12364_;
goto v___jp_12343_;
}
else
{
uint8_t v___x_12365_;
v___x_12365_ = 0;
v___y_12344_ = v___y_12356_;
v___y_12345_ = v___y_12358_;
v___y_12346_ = v___y_12357_;
v___y_12347_ = v___y_12360_;
v___y_12348_ = v___y_12359_;
v___y_12349_ = v___x_12361_;
v___y_12350_ = v___x_12365_;
goto v___jp_12343_;
}
}
v___jp_12368_:
{
uint64_t v___x_12372_; uint64_t v_rawG64_12373_; uint64_t v_rawU64_12374_; uint8_t v___x_12375_;
v___x_12372_ = lean_uint32_to_uint64(v_deltaCents_12307_);
v_rawG64_12373_ = lean_uint64_add(v___x_12367_, v___x_12372_);
v_rawU64_12374_ = lean_uint64_add(v___y_12370_, v___x_12372_);
v___x_12375_ = lean_uint64_dec_lt(v_maxLedger64_12366_, v_rawG64_12373_);
if (v___x_12375_ == 0)
{
uint8_t v___x_12376_;
v___x_12376_ = lean_uint64_dec_lt(v_maxLedger64_12366_, v_rawU64_12374_);
v___y_12356_ = v_rawU64_12374_;
v___y_12357_ = v___y_12371_;
v___y_12358_ = v___y_12369_;
v___y_12359_ = v_rawG64_12373_;
v___y_12360_ = v___x_12376_;
goto v___jp_12355_;
}
else
{
v___y_12356_ = v_rawU64_12374_;
v___y_12357_ = v___y_12371_;
v___y_12358_ = v___y_12369_;
v___y_12359_ = v_rawG64_12373_;
v___y_12360_ = v___x_12375_;
goto v___jp_12355_;
}
}
v___jp_12377_:
{
uint64_t v___x_12379_; uint8_t v___x_12380_;
v___x_12379_ = lean_uint32_to_uint64(v_userSpentCents_12305_);
v___x_12380_ = lean_uint64_dec_le(v___x_12379_, v_maxLedger64_12366_);
if (v___x_12380_ == 0)
{
v___y_12369_ = v___y_12378_;
v___y_12370_ = v___x_12379_;
v___y_12371_ = v_maxLedger64_12366_;
goto v___jp_12368_;
}
else
{
v___y_12369_ = v___y_12378_;
v___y_12370_ = v___x_12379_;
v___y_12371_ = v___x_12379_;
goto v___jp_12368_;
}
}
}
}

LEAN_EXPORT uint32_t orb_privd_user_exec_step(uint8_t v_peerIsNodeUid_12398_, uint8_t v_leaseVerified_12399_, uint8_t v_nodeAdminOnly_12400_, uint8_t v_callerRole_12401_, uint8_t v_usernameValid_12402_, uint32_t v_targetUid_12403_, uint32_t v_targetGid_12404_, uint8_t v_gidDisjointPriv_12405_, uint8_t v_homeConfinedNoSymlink_12406_, uint8_t v_elanRootOwned_12407_){
_start:
{
uint8_t v___x_12408_; uint8_t v___x_12429_;
v___x_12408_ = 1;
v___x_12429_ = lean_uint8_dec_eq(v_peerIsNodeUid_12398_, v___x_12408_);
if (v___x_12429_ == 0)
{
uint32_t v___x_12430_;
v___x_12430_ = 256;
return v___x_12430_;
}
else
{
uint8_t v___x_12431_;
v___x_12431_ = lean_uint8_dec_eq(v_leaseVerified_12399_, v___x_12408_);
if (v___x_12431_ == 0)
{
uint32_t v___x_12432_;
v___x_12432_ = 512;
return v___x_12432_;
}
else
{
uint8_t v___x_12433_;
v___x_12433_ = lean_uint8_dec_lt(v___x_12408_, v_callerRole_12401_);
if (v___x_12433_ == 0)
{
uint8_t v___x_12434_; uint8_t v___x_12435_;
v___x_12434_ = 0;
v___x_12435_ = lean_uint8_dec_eq(v_callerRole_12401_, v___x_12434_);
if (v___x_12435_ == 0)
{
goto v___jp_12409_;
}
else
{
uint8_t v___x_12436_;
v___x_12436_ = lean_uint8_dec_eq(v_nodeAdminOnly_12400_, v___x_12434_);
if (v___x_12436_ == 0)
{
uint32_t v___x_12437_;
v___x_12437_ = 1024;
return v___x_12437_;
}
else
{
goto v___jp_12409_;
}
}
}
else
{
uint32_t v___x_12438_;
v___x_12438_ = 768;
return v___x_12438_;
}
}
}
v___jp_12409_:
{
uint8_t v___x_12410_;
v___x_12410_ = lean_uint8_dec_eq(v_usernameValid_12402_, v___x_12408_);
if (v___x_12410_ == 0)
{
uint32_t v___x_12411_;
v___x_12411_ = 1280;
return v___x_12411_;
}
else
{
uint32_t v___x_12412_; uint8_t v___x_12413_;
v___x_12412_ = 2000;
v___x_12413_ = lean_uint32_dec_lt(v_targetUid_12403_, v___x_12412_);
if (v___x_12413_ == 0)
{
uint32_t v___x_12414_; uint8_t v___x_12415_;
v___x_12414_ = 65534;
v___x_12415_ = lean_uint32_dec_le(v___x_12414_, v_targetUid_12403_);
if (v___x_12415_ == 0)
{
uint8_t v___x_12416_;
v___x_12416_ = lean_uint32_dec_lt(v_targetGid_12404_, v___x_12412_);
if (v___x_12416_ == 0)
{
uint8_t v___x_12417_;
v___x_12417_ = lean_uint32_dec_le(v___x_12414_, v_targetGid_12404_);
if (v___x_12417_ == 0)
{
uint8_t v___x_12418_;
v___x_12418_ = lean_uint8_dec_eq(v_gidDisjointPriv_12405_, v___x_12408_);
if (v___x_12418_ == 0)
{
uint32_t v___x_12419_;
v___x_12419_ = 1792;
return v___x_12419_;
}
else
{
uint8_t v___x_12420_;
v___x_12420_ = lean_uint8_dec_eq(v_homeConfinedNoSymlink_12406_, v___x_12408_);
if (v___x_12420_ == 0)
{
uint32_t v___x_12421_;
v___x_12421_ = 2048;
return v___x_12421_;
}
else
{
uint8_t v___x_12422_;
v___x_12422_ = lean_uint8_dec_eq(v_elanRootOwned_12407_, v___x_12408_);
if (v___x_12422_ == 0)
{
uint32_t v___x_12423_;
v___x_12423_ = 2304;
return v___x_12423_;
}
else
{
uint32_t v___x_12424_;
v___x_12424_ = 1;
return v___x_12424_;
}
}
}
}
else
{
uint32_t v___x_12425_;
v___x_12425_ = 1536;
return v___x_12425_;
}
}
else
{
uint32_t v___x_12426_;
v___x_12426_ = 1536;
return v___x_12426_;
}
}
else
{
uint32_t v___x_12427_;
v___x_12427_ = 1536;
return v___x_12427_;
}
}
else
{
uint32_t v___x_12428_;
v___x_12428_ = 1536;
return v___x_12428_;
}
}
}
}
}

LEAN_EXPORT uint8_t orb_recover_answer_step(uint8_t v_version_12461_, uint8_t v_sameScope_12462_, uint8_t v_terminalKind_12463_, uint8_t v_exhausted_12464_, uint64_t v_covered_12465_, uint64_t v_after_12466_, uint64_t v_through_12467_, uint64_t v_terminalSeq_12468_, uint64_t v_messageSeq_12469_, uint64_t v_revision_12470_, uint64_t v_rowSeq_12471_, uint64_t v_rowRevision_12472_){
_start:
{
uint8_t v___y_12474_; uint8_t v___y_12475_; uint8_t v___y_12479_; uint8_t v___y_12480_; uint8_t v___y_12481_; uint8_t v___y_12485_; uint8_t v___y_12486_; uint8_t v___y_12487_; uint8_t v___y_12488_; uint8_t v___y_12491_; uint8_t v___y_12492_; uint8_t v___y_12493_; uint64_t v___y_12494_; uint8_t v___y_12511_; uint8_t v___y_12512_; uint8_t v___y_12515_; uint8_t v___y_12516_; uint8_t v___y_12517_; uint8_t v___y_12534_; uint8_t v___x_12547_;
v___x_12547_ = lean_uint64_dec_lt(v_through_12467_, v_after_12466_);
if (v___x_12547_ == 0)
{
uint8_t v___x_12548_;
v___x_12548_ = lean_uint64_dec_lt(v_covered_12465_, v_through_12467_);
if (v___x_12548_ == 0)
{
v___y_12534_ = v___x_12548_;
goto v___jp_12533_;
}
else
{
uint8_t v___x_12549_;
v___x_12549_ = lean_uint64_dec_eq(v_after_12466_, v_covered_12465_);
if (v___x_12549_ == 0)
{
v___y_12534_ = v___x_12548_;
goto v___jp_12533_;
}
else
{
v___y_12534_ = v___x_12547_;
goto v___jp_12533_;
}
}
}
else
{
v___y_12534_ = v___x_12547_;
goto v___jp_12533_;
}
v___jp_12473_:
{
if (v___y_12474_ == 0)
{
return v___y_12475_;
}
else
{
uint8_t v___x_12476_; uint8_t v___x_12477_;
v___x_12476_ = 16;
v___x_12477_ = lean_uint8_add(v___y_12475_, v___x_12476_);
return v___x_12477_;
}
}
v___jp_12478_:
{
uint8_t v___x_12482_;
v___x_12482_ = lean_uint8_dec_eq(v_exhausted_12464_, v___y_12480_);
if (v___x_12482_ == 0)
{
v___y_12474_ = v___y_12481_;
v___y_12475_ = v___y_12479_;
goto v___jp_12473_;
}
else
{
uint8_t v___x_12483_;
v___x_12483_ = 8;
v___y_12474_ = v___y_12481_;
v___y_12475_ = v___x_12483_;
goto v___jp_12473_;
}
}
v___jp_12484_:
{
uint8_t v___x_12489_;
v___x_12489_ = lean_uint64_dec_eq(v_rowRevision_12472_, v_revision_12470_);
if (v___x_12489_ == 0)
{
v___y_12479_ = v___y_12485_;
v___y_12480_ = v___y_12486_;
v___y_12481_ = v___y_12488_;
goto v___jp_12478_;
}
else
{
v___y_12474_ = v___y_12488_;
v___y_12475_ = v___y_12487_;
goto v___jp_12473_;
}
}
v___jp_12490_:
{
uint8_t v___x_12495_; uint8_t v___x_12496_;
v___x_12495_ = 0;
v___x_12496_ = lean_uint8_dec_eq(v_terminalKind_12463_, v___x_12495_);
if (v___x_12496_ == 0)
{
uint8_t v___x_12497_; uint8_t v___x_12498_;
v___x_12497_ = 2;
v___x_12498_ = lean_uint8_dec_eq(v_terminalKind_12463_, v___x_12497_);
if (v___x_12498_ == 0)
{
uint8_t v___x_12499_; uint8_t v___x_12500_;
v___x_12499_ = 3;
v___x_12500_ = lean_uint8_dec_eq(v_terminalKind_12463_, v___x_12499_);
if (v___x_12500_ == 0)
{
uint8_t v___x_12501_; uint8_t v___x_12502_;
v___x_12501_ = 4;
v___x_12502_ = lean_uint8_dec_eq(v_terminalKind_12463_, v___x_12501_);
if (v___x_12502_ == 0)
{
uint8_t v___x_12503_;
v___x_12503_ = lean_uint64_dec_lt(v___y_12494_, v_terminalSeq_12468_);
if (v___x_12503_ == 0)
{
uint8_t v___x_12504_;
v___x_12504_ = lean_uint64_dec_eq(v_rowSeq_12471_, v_messageSeq_12469_);
if (v___x_12504_ == 0)
{
if (v___y_12491_ == 0)
{
v___y_12485_ = v___x_12499_;
v___y_12486_ = v___y_12492_;
v___y_12487_ = v___x_12501_;
v___y_12488_ = v___y_12493_;
goto v___jp_12484_;
}
else
{
v___y_12479_ = v___x_12499_;
v___y_12480_ = v___y_12492_;
v___y_12481_ = v___y_12493_;
goto v___jp_12478_;
}
}
else
{
v___y_12485_ = v___x_12499_;
v___y_12486_ = v___y_12492_;
v___y_12487_ = v___x_12501_;
v___y_12488_ = v___y_12493_;
goto v___jp_12484_;
}
}
else
{
uint8_t v___x_12505_;
v___x_12505_ = lean_uint8_dec_eq(v_exhausted_12464_, v___y_12492_);
if (v___x_12505_ == 0)
{
v___y_12474_ = v___y_12493_;
v___y_12475_ = v___x_12497_;
goto v___jp_12473_;
}
else
{
uint8_t v___x_12506_;
v___x_12506_ = 8;
v___y_12474_ = v___y_12493_;
v___y_12475_ = v___x_12506_;
goto v___jp_12473_;
}
}
}
else
{
uint8_t v___x_12507_;
v___x_12507_ = 7;
v___y_12474_ = v___y_12493_;
v___y_12475_ = v___x_12507_;
goto v___jp_12473_;
}
}
else
{
uint8_t v___x_12508_;
v___x_12508_ = 6;
v___y_12474_ = v___y_12493_;
v___y_12475_ = v___x_12508_;
goto v___jp_12473_;
}
}
else
{
uint8_t v___x_12509_;
v___x_12509_ = 5;
v___y_12474_ = v___y_12493_;
v___y_12475_ = v___x_12509_;
goto v___jp_12473_;
}
}
else
{
v___y_12474_ = v___y_12493_;
v___y_12475_ = v___y_12492_;
goto v___jp_12473_;
}
}
v___jp_12510_:
{
uint8_t v___x_12513_;
v___x_12513_ = lean_uint64_dec_lt(v_covered_12465_, v_through_12467_);
if (v___x_12513_ == 0)
{
v___y_12491_ = v___y_12511_;
v___y_12492_ = v___y_12512_;
v___y_12493_ = v___x_12513_;
v___y_12494_ = v_covered_12465_;
goto v___jp_12490_;
}
else
{
v___y_12491_ = v___y_12511_;
v___y_12492_ = v___y_12512_;
v___y_12493_ = v___x_12513_;
v___y_12494_ = v_through_12467_;
goto v___jp_12490_;
}
}
v___jp_12514_:
{
uint8_t v___x_12518_;
v___x_12518_ = lean_uint8_dec_eq(v_version_12461_, v___y_12516_);
if (v___x_12518_ == 0)
{
uint8_t v___x_12519_;
v___x_12519_ = 0;
return v___x_12519_;
}
else
{
uint8_t v___x_12520_;
v___x_12520_ = lean_uint8_dec_eq(v_sameScope_12462_, v___y_12516_);
if (v___x_12520_ == 0)
{
uint8_t v___x_12521_;
v___x_12521_ = 0;
return v___x_12521_;
}
else
{
uint8_t v___x_12522_; uint8_t v___x_12523_;
v___x_12522_ = 4;
v___x_12523_ = lean_uint8_dec_lt(v___x_12522_, v_terminalKind_12463_);
if (v___x_12523_ == 0)
{
uint8_t v___x_12524_;
v___x_12524_ = lean_uint8_dec_lt(v___y_12516_, v_exhausted_12464_);
if (v___x_12524_ == 0)
{
if (v___y_12515_ == 0)
{
if (v___y_12517_ == 0)
{
uint64_t v___x_12525_; uint8_t v___x_12526_;
v___x_12525_ = 0ULL;
v___x_12526_ = lean_uint64_dec_eq(v_rowSeq_12471_, v___x_12525_);
if (v___x_12526_ == 0)
{
v___y_12511_ = v___x_12520_;
v___y_12512_ = v___y_12516_;
goto v___jp_12510_;
}
else
{
uint8_t v___x_12527_;
v___x_12527_ = lean_uint64_dec_eq(v_rowRevision_12472_, v___x_12525_);
if (v___x_12527_ == 0)
{
uint8_t v___x_12528_;
v___x_12528_ = 0;
return v___x_12528_;
}
else
{
v___y_12511_ = v___x_12520_;
v___y_12512_ = v___y_12516_;
goto v___jp_12510_;
}
}
}
else
{
uint8_t v___x_12529_;
v___x_12529_ = 0;
return v___x_12529_;
}
}
else
{
uint8_t v___x_12530_;
v___x_12530_ = 0;
return v___x_12530_;
}
}
else
{
uint8_t v___x_12531_;
v___x_12531_ = 0;
return v___x_12531_;
}
}
else
{
uint8_t v___x_12532_;
v___x_12532_ = 0;
return v___x_12532_;
}
}
}
}
v___jp_12533_:
{
uint8_t v___x_12535_; uint8_t v___x_12536_;
v___x_12535_ = 1;
v___x_12536_ = lean_uint8_dec_eq(v_terminalKind_12463_, v___x_12535_);
if (v___x_12536_ == 0)
{
uint64_t v___x_12537_; uint8_t v___x_12538_;
v___x_12537_ = 0ULL;
v___x_12538_ = lean_uint64_dec_eq(v_messageSeq_12469_, v___x_12537_);
if (v___x_12538_ == 0)
{
uint8_t v___x_12539_;
v___x_12539_ = 1;
v___y_12515_ = v___y_12534_;
v___y_12516_ = v___x_12535_;
v___y_12517_ = v___x_12539_;
goto v___jp_12514_;
}
else
{
uint8_t v___x_12540_;
v___x_12540_ = lean_uint64_dec_eq(v_revision_12470_, v___x_12537_);
if (v___x_12540_ == 0)
{
v___y_12515_ = v___y_12534_;
v___y_12516_ = v___x_12535_;
v___y_12517_ = v___x_12538_;
goto v___jp_12514_;
}
else
{
uint8_t v___x_12541_; uint8_t v___x_12542_; uint8_t v___x_12543_;
v___x_12541_ = 0;
v___x_12542_ = lean_uint8_dec_eq(v_terminalKind_12463_, v___x_12541_);
v___x_12543_ = lean_uint64_dec_eq(v_terminalSeq_12468_, v___x_12537_);
if (v___x_12543_ == 0)
{
if (v___x_12542_ == 0)
{
v___y_12515_ = v___y_12534_;
v___y_12516_ = v___x_12535_;
v___y_12517_ = v___x_12536_;
goto v___jp_12514_;
}
else
{
v___y_12515_ = v___y_12534_;
v___y_12516_ = v___x_12535_;
v___y_12517_ = v___x_12540_;
goto v___jp_12514_;
}
}
else
{
if (v___x_12542_ == 0)
{
v___y_12515_ = v___y_12534_;
v___y_12516_ = v___x_12535_;
v___y_12517_ = v___x_12540_;
goto v___jp_12514_;
}
else
{
v___y_12515_ = v___y_12534_;
v___y_12516_ = v___x_12535_;
v___y_12517_ = v___x_12536_;
goto v___jp_12514_;
}
}
}
}
}
else
{
uint64_t v___x_12544_; uint8_t v___x_12545_;
v___x_12544_ = 0ULL;
v___x_12545_ = lean_uint64_dec_eq(v_messageSeq_12469_, v___x_12544_);
if (v___x_12545_ == 0)
{
uint8_t v___x_12546_;
v___x_12546_ = lean_uint64_dec_lt(v_terminalSeq_12468_, v_messageSeq_12469_);
v___y_12515_ = v___y_12534_;
v___y_12516_ = v___x_12535_;
v___y_12517_ = v___x_12546_;
goto v___jp_12514_;
}
else
{
v___y_12515_ = v___y_12534_;
v___y_12516_ = v___x_12535_;
v___y_12517_ = v___x_12545_;
goto v___jp_12514_;
}
}
}
}
}

LEAN_EXPORT uint8_t orb_send_reconcile_step(uint8_t v_version_12576_, uint8_t v_phase_12577_, uint8_t v_evidence_12578_, uint8_t v_validKey_12579_, uint8_t v_sameKey_12580_, uint8_t v_draftInScope_12581_, uint64_t v_revision_12582_, uint64_t v_draftRevision_12583_){
_start:
{
uint8_t v___x_12584_; uint8_t v___x_12585_;
v___x_12584_ = 1;
v___x_12585_ = lean_uint8_dec_eq(v_version_12576_, v___x_12584_);
if (v___x_12585_ == 0)
{
uint8_t v___x_12586_;
v___x_12586_ = 255;
return v___x_12586_;
}
else
{
uint8_t v___x_12587_; uint8_t v___x_12588_;
v___x_12587_ = 3;
v___x_12588_ = lean_uint8_dec_lt(v___x_12587_, v_phase_12577_);
if (v___x_12588_ == 0)
{
uint8_t v___x_12589_;
v___x_12589_ = lean_uint8_dec_lt(v___x_12587_, v_evidence_12578_);
if (v___x_12589_ == 0)
{
uint8_t v___x_12590_;
v___x_12590_ = lean_uint8_dec_lt(v___x_12584_, v_validKey_12579_);
if (v___x_12590_ == 0)
{
uint8_t v___x_12591_;
v___x_12591_ = lean_uint8_dec_lt(v___x_12584_, v_sameKey_12580_);
if (v___x_12591_ == 0)
{
uint8_t v___x_12592_;
v___x_12592_ = lean_uint8_dec_lt(v___x_12584_, v_draftInScope_12581_);
if (v___x_12592_ == 0)
{
uint8_t v___x_12593_;
v___x_12593_ = lean_uint8_dec_eq(v_phase_12577_, v___x_12587_);
if (v___x_12593_ == 0)
{
uint8_t v___x_12594_; uint8_t v___x_12595_;
v___x_12594_ = 0;
v___x_12595_ = lean_uint8_dec_eq(v_validKey_12579_, v___x_12594_);
if (v___x_12595_ == 0)
{
uint8_t v___x_12596_;
v___x_12596_ = lean_uint8_dec_eq(v_sameKey_12580_, v___x_12594_);
if (v___x_12596_ == 0)
{
uint8_t v___x_12597_;
v___x_12597_ = lean_uint8_dec_eq(v_evidence_12578_, v___x_12584_);
if (v___x_12597_ == 0)
{
uint8_t v___x_12598_; uint8_t v___x_12599_;
v___x_12598_ = 2;
v___x_12599_ = lean_uint8_dec_eq(v_evidence_12578_, v___x_12598_);
if (v___x_12599_ == 0)
{
uint8_t v___x_12600_;
v___x_12600_ = lean_uint8_dec_eq(v_evidence_12578_, v___x_12587_);
if (v___x_12600_ == 0)
{
return v_phase_12577_;
}
else
{
uint8_t v___x_12601_;
v___x_12601_ = lean_uint8_dec_eq(v_phase_12577_, v___x_12594_);
if (v___x_12601_ == 0)
{
return v_phase_12577_;
}
else
{
return v___x_12584_;
}
}
}
else
{
return v___x_12598_;
}
}
else
{
uint8_t v___x_12602_;
v___x_12602_ = lean_uint8_dec_eq(v_draftInScope_12581_, v___x_12584_);
if (v___x_12602_ == 0)
{
return v___x_12587_;
}
else
{
uint8_t v___x_12603_;
v___x_12603_ = lean_uint64_dec_eq(v_revision_12582_, v_draftRevision_12583_);
if (v___x_12603_ == 0)
{
return v___x_12587_;
}
else
{
uint8_t v___x_12604_;
v___x_12604_ = 7;
return v___x_12604_;
}
}
}
}
else
{
return v_phase_12577_;
}
}
else
{
return v_phase_12577_;
}
}
else
{
return v_phase_12577_;
}
}
else
{
uint8_t v___x_12605_;
v___x_12605_ = 255;
return v___x_12605_;
}
}
else
{
uint8_t v___x_12606_;
v___x_12606_ = 255;
return v___x_12606_;
}
}
else
{
uint8_t v___x_12607_;
v___x_12607_ = 255;
return v___x_12607_;
}
}
else
{
uint8_t v___x_12608_;
v___x_12608_ = 255;
return v___x_12608_;
}
}
else
{
uint8_t v___x_12609_;
v___x_12609_ = 255;
return v___x_12609_;
}
}
}
}

LEAN_EXPORT uint64_t orb_measure_answer_step(uint8_t v_version_12628_, uint8_t v_pending_12629_, uint8_t v_signal_12630_, uint8_t v_flags_12631_, uint64_t v_deadlineMs_12632_, uint64_t v_first_12633_, uint64_t v_scope_12634_, uint64_t v_navigation_12635_, uint64_t v_eventScope_12636_, uint64_t v_eventNavigation_12637_, uint64_t v_elapsedUs_12638_, uint64_t v_checked_12639_, uint64_t v_rendered_12640_){
_start:
{
uint8_t v___x_12641_; uint8_t v___y_12643_; uint64_t v___y_12644_; uint64_t v___y_12645_; uint64_t v___y_12646_; uint64_t v___y_12647_; uint8_t v___y_12756_; uint8_t v___x_12758_;
v___x_12641_ = 1;
v___x_12758_ = lean_uint8_dec_eq(v_version_12628_, v___x_12641_);
if (v___x_12758_ == 0)
{
uint64_t v___x_12759_;
v___x_12759_ = 255ULL;
return v___x_12759_;
}
else
{
uint8_t v___x_12760_; uint8_t v___x_12761_;
v___x_12760_ = 2;
v___x_12761_ = lean_uint8_dec_lt(v___x_12760_, v_pending_12629_);
if (v___x_12761_ == 0)
{
uint8_t v___x_12762_; uint8_t v___x_12763_;
v___x_12762_ = 8;
v___x_12763_ = lean_uint8_dec_lt(v___x_12762_, v_signal_12630_);
if (v___x_12763_ == 0)
{
uint8_t v___x_12764_; uint8_t v___x_12765_;
v___x_12764_ = 0;
v___x_12765_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12764_);
if (v___x_12765_ == 0)
{
uint8_t v___x_12766_;
v___x_12766_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12762_);
if (v___x_12766_ == 0)
{
uint8_t v___x_12767_; uint8_t v___x_12768_;
v___x_12767_ = 6;
v___x_12768_ = lean_uint8_dec_le(v___x_12767_, v_signal_12630_);
if (v___x_12768_ == 0)
{
uint8_t v___x_12769_; uint8_t v___x_12770_;
v___x_12769_ = 3;
v___x_12770_ = lean_uint8_dec_lt(v___x_12769_, v_flags_12631_);
v___y_12756_ = v___x_12770_;
goto v___jp_12755_;
}
else
{
uint8_t v___x_12771_;
v___x_12771_ = lean_uint8_dec_eq(v_flags_12631_, v___x_12764_);
if (v___x_12771_ == 0)
{
uint64_t v___x_12772_;
v___x_12772_ = 255ULL;
return v___x_12772_;
}
else
{
goto v___jp_12747_;
}
}
}
else
{
uint32_t v___x_12773_; uint32_t v___x_12774_; uint32_t v___x_12775_; uint32_t v___x_12776_; uint8_t v___x_12777_;
v___x_12773_ = lean_uint8_to_uint32(v_flags_12631_);
v___x_12774_ = 236;
v___x_12775_ = lean_uint32_land(v___x_12773_, v___x_12774_);
v___x_12776_ = 0;
v___x_12777_ = lean_uint32_dec_eq(v___x_12775_, v___x_12776_);
if (v___x_12777_ == 0)
{
uint64_t v___x_12778_;
v___x_12778_ = 255ULL;
return v___x_12778_;
}
else
{
goto v___jp_12747_;
}
}
}
else
{
uint8_t v___x_12779_; uint8_t v___x_12780_;
v___x_12779_ = 15;
v___x_12780_ = lean_uint8_dec_lt(v___x_12779_, v_flags_12631_);
v___y_12756_ = v___x_12780_;
goto v___jp_12755_;
}
}
else
{
uint64_t v___x_12781_;
v___x_12781_ = 255ULL;
return v___x_12781_;
}
}
else
{
uint64_t v___x_12782_;
v___x_12782_ = 255ULL;
return v___x_12782_;
}
}
v___jp_12642_:
{
uint64_t v_result_12648_; uint8_t v___x_12649_; uint8_t v___x_12650_;
v_result_12648_ = lean_uint64_shift_left(v___y_12647_, v___y_12645_);
v___x_12649_ = 0;
v___x_12650_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12649_);
if (v___x_12650_ == 0)
{
uint8_t v___x_12651_;
v___x_12651_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12641_);
if (v___x_12651_ == 0)
{
uint8_t v___x_12652_; uint8_t v___x_12653_;
v___x_12652_ = 2;
v___x_12653_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12652_);
if (v___x_12653_ == 0)
{
uint8_t v___x_12654_; uint8_t v___x_12655_;
v___x_12654_ = 3;
v___x_12655_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12654_);
if (v___x_12655_ == 0)
{
uint8_t v___x_12656_; uint8_t v___x_12657_;
v___x_12656_ = 4;
v___x_12657_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12656_);
if (v___x_12657_ == 0)
{
uint8_t v___x_12658_; uint8_t v___x_12659_;
v___x_12658_ = 5;
v___x_12659_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12658_);
if (v___x_12659_ == 0)
{
uint64_t v___x_12660_;
v___x_12660_ = 9ULL;
return v___x_12660_;
}
else
{
uint64_t v___x_12661_; uint64_t v___x_12662_;
v___x_12661_ = 11ULL;
v___x_12662_ = lean_uint64_add(v___x_12661_, v_result_12648_);
return v___x_12662_;
}
}
else
{
uint64_t v___x_12663_; uint64_t v___x_12664_;
v___x_12663_ = 10ULL;
v___x_12664_ = lean_uint64_add(v___x_12663_, v_result_12648_);
return v___x_12664_;
}
}
else
{
uint64_t v___x_12665_; uint64_t v___x_12666_;
v___x_12665_ = 5ULL;
v___x_12666_ = lean_uint64_add(v___x_12665_, v_result_12648_);
return v___x_12666_;
}
}
else
{
uint64_t v___x_12667_; uint64_t v___x_12668_;
v___x_12667_ = 3ULL;
v___x_12668_ = lean_uint64_add(v___x_12667_, v_result_12648_);
return v___x_12668_;
}
}
else
{
if (v___y_12643_ == 0)
{
return v___y_12646_;
}
else
{
uint64_t v___x_12669_; uint64_t v___x_12670_;
v___x_12669_ = 2ULL;
v___x_12670_ = lean_uint64_add(v___x_12669_, v_result_12648_);
return v___x_12670_;
}
}
}
else
{
uint8_t v___x_12671_; uint8_t v___x_12672_;
v___x_12671_ = 15;
v___x_12672_ = lean_uint8_dec_eq(v_flags_12631_, v___x_12671_);
if (v___x_12672_ == 0)
{
return v___y_12646_;
}
else
{
uint64_t v___x_12673_; uint8_t v___x_12674_;
v___x_12673_ = 0ULL;
v___x_12674_ = lean_uint64_dec_eq(v_checked_12639_, v___x_12673_);
if (v___x_12674_ == 0)
{
uint8_t v___x_12675_;
v___x_12675_ = lean_uint64_dec_eq(v_checked_12639_, v_rendered_12640_);
if (v___x_12675_ == 0)
{
return v___y_12646_;
}
else
{
uint64_t v___x_12676_; uint64_t v___x_12677_; uint64_t v___x_12678_; uint64_t v___x_12679_; uint64_t v___x_12680_;
v___x_12676_ = 4ULL;
v___x_12677_ = lean_uint64_add(v___x_12676_, v_result_12648_);
v___x_12678_ = 24ULL;
v___x_12679_ = lean_uint64_shift_left(v___y_12644_, v___x_12678_);
v___x_12680_ = lean_uint64_add(v___x_12677_, v___x_12679_);
return v___x_12680_;
}
}
else
{
return v___y_12646_;
}
}
}
}
v___jp_12681_:
{
uint64_t v___x_12682_; uint64_t v___x_12683_; uint64_t v___x_12684_; uint64_t v___x_12685_; uint64_t v___x_12686_; uint64_t v_keep_12687_; uint8_t v___x_12688_;
v___x_12682_ = lean_uint8_to_uint64(v_pending_12629_);
v___x_12683_ = 1ULL;
v___x_12684_ = lean_uint64_add(v___x_12682_, v___x_12683_);
v___x_12685_ = 8ULL;
v___x_12686_ = lean_uint64_shift_left(v_first_12633_, v___x_12685_);
v_keep_12687_ = lean_uint64_add(v___x_12684_, v___x_12686_);
v___x_12688_ = lean_uint64_dec_eq(v_scope_12634_, v_eventScope_12636_);
if (v___x_12688_ == 0)
{
return v_keep_12687_;
}
else
{
uint8_t v___x_12689_;
v___x_12689_ = lean_uint64_dec_eq(v_navigation_12635_, v_eventNavigation_12637_);
if (v___x_12689_ == 0)
{
return v_keep_12687_;
}
else
{
uint8_t v___x_12690_; uint8_t v___x_12691_;
v___x_12690_ = 7;
v___x_12691_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12690_);
if (v___x_12691_ == 0)
{
uint8_t v___x_12692_; uint8_t v___x_12693_;
v___x_12692_ = 8;
v___x_12693_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12692_);
if (v___x_12693_ == 0)
{
uint64_t v___x_12694_; uint64_t v___x_12695_; uint8_t v___x_12696_;
v___x_12694_ = 1000ULL;
v___x_12695_ = lean_uint64_mul(v_deadlineMs_12632_, v___x_12694_);
v___x_12696_ = lean_uint64_dec_le(v___x_12695_, v_elapsedUs_12638_);
if (v___x_12696_ == 0)
{
uint32_t v___x_12697_; uint32_t v___x_12698_; uint32_t v___x_12699_; uint8_t v_visible_12700_; uint64_t v___x_12701_; uint64_t v___x_12702_; uint64_t v___x_12703_; uint64_t v_now_12704_;
v___x_12697_ = lean_uint8_to_uint32(v_flags_12631_);
v___x_12698_ = 3;
v___x_12699_ = lean_uint32_land(v___x_12697_, v___x_12698_);
v_visible_12700_ = lean_uint32_dec_eq(v___x_12699_, v___x_12698_);
v___x_12701_ = 999ULL;
v___x_12702_ = lean_uint64_add(v_elapsedUs_12638_, v___x_12701_);
v___x_12703_ = lean_uint64_div(v___x_12702_, v___x_12694_);
v_now_12704_ = lean_uint64_add(v___x_12703_, v___x_12683_);
if (v_visible_12700_ == 0)
{
v___y_12643_ = v_visible_12700_;
v___y_12644_ = v_now_12704_;
v___y_12645_ = v___x_12685_;
v___y_12646_ = v_keep_12687_;
v___y_12647_ = v_first_12633_;
goto v___jp_12642_;
}
else
{
uint64_t v___x_12705_; uint8_t v___x_12706_;
v___x_12705_ = 0ULL;
v___x_12706_ = lean_uint64_dec_eq(v_first_12633_, v___x_12705_);
if (v___x_12706_ == 0)
{
v___y_12643_ = v_visible_12700_;
v___y_12644_ = v_now_12704_;
v___y_12645_ = v___x_12685_;
v___y_12646_ = v_keep_12687_;
v___y_12647_ = v_first_12633_;
goto v___jp_12642_;
}
else
{
v___y_12643_ = v_visible_12700_;
v___y_12644_ = v_now_12704_;
v___y_12645_ = v___x_12685_;
v___y_12646_ = v_keep_12687_;
v___y_12647_ = v_now_12704_;
goto v___jp_12642_;
}
}
}
else
{
return v_keep_12687_;
}
}
else
{
uint64_t v___x_12707_; uint64_t v___x_12708_; uint8_t v___x_12709_;
v___x_12707_ = 1000ULL;
v___x_12708_ = lean_uint64_mul(v_deadlineMs_12632_, v___x_12707_);
v___x_12709_ = lean_uint64_dec_lt(v_elapsedUs_12638_, v___x_12708_);
if (v___x_12709_ == 0)
{
uint8_t v___x_12710_; uint8_t v___x_12711_;
v___x_12710_ = 19;
v___x_12711_ = lean_uint8_dec_eq(v_flags_12631_, v___x_12710_);
if (v___x_12711_ == 0)
{
uint64_t v___x_12712_;
v___x_12712_ = 12ULL;
return v___x_12712_;
}
else
{
uint8_t v___x_12713_; uint8_t v___x_12714_;
v___x_12713_ = 0;
v___x_12714_ = lean_uint8_dec_eq(v_pending_12629_, v___x_12713_);
if (v___x_12714_ == 0)
{
uint64_t v___x_12715_; uint64_t v___x_12716_; uint64_t v___x_12717_;
v___x_12715_ = 5ULL;
v___x_12716_ = lean_uint64_add(v___x_12682_, v___x_12715_);
v___x_12717_ = lean_uint64_add(v___x_12716_, v___x_12686_);
return v___x_12717_;
}
else
{
return v___x_12685_;
}
}
}
else
{
return v_keep_12687_;
}
}
}
else
{
uint64_t v___x_12718_;
v___x_12718_ = 12ULL;
return v___x_12718_;
}
}
}
}
v___jp_12719_:
{
uint8_t v___x_12720_;
v___x_12720_ = lean_uint8_dec_eq(v_pending_12629_, v___x_12641_);
if (v___x_12720_ == 0)
{
goto v___jp_12681_;
}
else
{
uint64_t v___x_12721_; uint8_t v___x_12722_;
v___x_12721_ = 0ULL;
v___x_12722_ = lean_uint64_dec_eq(v_first_12633_, v___x_12721_);
if (v___x_12722_ == 0)
{
goto v___jp_12681_;
}
else
{
uint64_t v___x_12723_;
v___x_12723_ = 255ULL;
return v___x_12723_;
}
}
}
v___jp_12724_:
{
uint64_t v___x_12725_; uint8_t v___x_12726_;
v___x_12725_ = 0ULL;
v___x_12726_ = lean_uint64_dec_eq(v_scope_12634_, v___x_12725_);
if (v___x_12726_ == 0)
{
uint8_t v___x_12727_;
v___x_12727_ = lean_uint64_dec_eq(v_navigation_12635_, v___x_12725_);
if (v___x_12727_ == 0)
{
uint8_t v___x_12728_;
v___x_12728_ = lean_uint64_dec_eq(v_eventScope_12636_, v___x_12725_);
if (v___x_12728_ == 0)
{
uint8_t v___x_12729_;
v___x_12729_ = lean_uint64_dec_eq(v_eventNavigation_12637_, v___x_12725_);
if (v___x_12729_ == 0)
{
uint8_t v___x_12730_;
v___x_12730_ = lean_uint64_dec_eq(v_deadlineMs_12632_, v___x_12725_);
if (v___x_12730_ == 0)
{
uint64_t v___x_12731_; uint8_t v___x_12732_;
v___x_12731_ = 60000ULL;
v___x_12732_ = lean_uint64_dec_lt(v___x_12731_, v_deadlineMs_12632_);
if (v___x_12732_ == 0)
{
uint64_t v___x_12733_; uint64_t v___x_12734_; uint8_t v___x_12735_;
v___x_12733_ = 1ULL;
v___x_12734_ = lean_uint64_add(v_deadlineMs_12632_, v___x_12733_);
v___x_12735_ = lean_uint64_dec_lt(v___x_12734_, v_first_12633_);
if (v___x_12735_ == 0)
{
uint8_t v___x_12736_; uint8_t v___x_12737_;
v___x_12736_ = 0;
v___x_12737_ = lean_uint8_dec_eq(v_pending_12629_, v___x_12736_);
if (v___x_12737_ == 0)
{
goto v___jp_12719_;
}
else
{
uint8_t v___x_12738_;
v___x_12738_ = lean_uint64_dec_eq(v_first_12633_, v___x_12725_);
if (v___x_12738_ == 0)
{
uint64_t v___x_12739_;
v___x_12739_ = 255ULL;
return v___x_12739_;
}
else
{
goto v___jp_12719_;
}
}
}
else
{
uint64_t v___x_12740_;
v___x_12740_ = 255ULL;
return v___x_12740_;
}
}
else
{
uint64_t v___x_12741_;
v___x_12741_ = 255ULL;
return v___x_12741_;
}
}
else
{
uint64_t v___x_12742_;
v___x_12742_ = 255ULL;
return v___x_12742_;
}
}
else
{
uint64_t v___x_12743_;
v___x_12743_ = 255ULL;
return v___x_12743_;
}
}
else
{
uint64_t v___x_12744_;
v___x_12744_ = 255ULL;
return v___x_12744_;
}
}
else
{
uint64_t v___x_12745_;
v___x_12745_ = 255ULL;
return v___x_12745_;
}
}
else
{
uint64_t v___x_12746_;
v___x_12746_ = 255ULL;
return v___x_12746_;
}
}
v___jp_12747_:
{
uint8_t v___x_12748_; uint8_t v___x_12749_;
v___x_12748_ = 0;
v___x_12749_ = lean_uint8_dec_eq(v_signal_12630_, v___x_12748_);
if (v___x_12749_ == 0)
{
uint64_t v___x_12750_; uint8_t v___x_12751_;
v___x_12750_ = 0ULL;
v___x_12751_ = lean_uint64_dec_eq(v_checked_12639_, v___x_12750_);
if (v___x_12751_ == 0)
{
uint64_t v___x_12752_;
v___x_12752_ = 255ULL;
return v___x_12752_;
}
else
{
uint8_t v___x_12753_;
v___x_12753_ = lean_uint64_dec_eq(v_rendered_12640_, v___x_12750_);
if (v___x_12753_ == 0)
{
uint64_t v___x_12754_;
v___x_12754_ = 255ULL;
return v___x_12754_;
}
else
{
goto v___jp_12724_;
}
}
}
else
{
goto v___jp_12724_;
}
}
v___jp_12755_:
{
if (v___y_12756_ == 0)
{
goto v___jp_12747_;
}
else
{
uint64_t v___x_12757_;
v___x_12757_ = 255ULL;
return v___x_12757_;
}
}
}
}

LEAN_EXPORT uint8_t orb_snapshot_admitted(uint8_t v_generation_12811_, uint8_t v_revision_12812_, uint8_t v_updated_12813_){
_start:
{
uint8_t v___x_12814_; uint8_t v___x_12815_;
v___x_12814_ = 2;
v___x_12815_ = lean_uint8_dec_lt(v___x_12814_, v_generation_12811_);
if (v___x_12815_ == 0)
{
uint8_t v___x_12816_;
v___x_12816_ = lean_uint8_dec_lt(v___x_12814_, v_revision_12812_);
if (v___x_12816_ == 0)
{
uint8_t v___x_12817_;
v___x_12817_ = lean_uint8_dec_lt(v___x_12814_, v_updated_12813_);
if (v___x_12817_ == 0)
{
uint8_t v___x_12818_; uint8_t v___x_12819_;
v___x_12818_ = 0;
v___x_12819_ = lean_uint8_dec_eq(v_generation_12811_, v___x_12818_);
if (v___x_12819_ == 0)
{
uint8_t v___x_12820_;
v___x_12820_ = lean_uint8_dec_eq(v_generation_12811_, v___x_12814_);
if (v___x_12820_ == 0)
{
return v___x_12818_;
}
else
{
uint8_t v___x_12821_;
v___x_12821_ = 1;
return v___x_12821_;
}
}
else
{
uint8_t v___x_12822_;
v___x_12822_ = lean_uint8_dec_eq(v_revision_12812_, v___x_12818_);
if (v___x_12822_ == 0)
{
uint8_t v___x_12823_;
v___x_12823_ = lean_uint8_dec_eq(v_revision_12812_, v___x_12814_);
if (v___x_12823_ == 0)
{
return v___x_12818_;
}
else
{
uint8_t v___x_12824_;
v___x_12824_ = 1;
return v___x_12824_;
}
}
else
{
uint8_t v___x_12825_; uint8_t v___x_12826_;
v___x_12825_ = 1;
v___x_12826_ = lean_uint8_dec_eq(v_updated_12813_, v___x_12825_);
if (v___x_12826_ == 0)
{
return v___x_12825_;
}
else
{
return v___x_12818_;
}
}
}
}
else
{
uint8_t v___x_12827_;
v___x_12827_ = 0;
return v___x_12827_;
}
}
else
{
uint8_t v___x_12828_;
v___x_12828_ = 0;
return v___x_12828_;
}
}
else
{
uint8_t v___x_12829_;
v___x_12829_ = 0;
return v___x_12829_;
}
}
}

LEAN_EXPORT uint8_t leansys_verify_slice_bounds(uint64_t v_off_124_, uint64_t v_len_125_, uint64_t v_cap_126_){
_start:
{
uint8_t v___x_127_;
v___x_127_ = lean_uint64_dec_le(v_off_124_, v_cap_126_);
if (v___x_127_ == 0)
{
uint8_t v___x_128_;
v___x_128_ = 0;
return v___x_128_;
}
else
{
uint64_t v___x_129_; uint8_t v___x_130_;
v___x_129_ = lean_uint64_sub(v_cap_126_, v_off_124_);
v___x_130_ = lean_uint64_dec_le(v_len_125_, v___x_129_);
if (v___x_130_ == 0)
{
uint8_t v___x_131_;
v___x_131_ = 0;
return v___x_131_;
}
else
{
uint8_t v___x_132_;
v___x_132_ = 1;
return v___x_132_;
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_wal_frame(uint32_t v_magic_314_, uint32_t v_payloadLen_315_, uint64_t v_actualBytes_316_, uint64_t v_expectedHash_317_, uint64_t v_computedHash_318_){
_start:
{
uint32_t v___x_319_; uint8_t v___x_320_;
v___x_319_ = 1280530771;
v___x_320_ = lean_uint32_dec_eq(v_magic_314_, v___x_319_);
if (v___x_320_ == 0)
{
uint8_t v___x_321_;
v___x_321_ = 0;
return v___x_321_;
}
else
{
uint32_t v___x_322_; uint8_t v___x_323_;
v___x_322_ = 0;
v___x_323_ = lean_uint32_dec_lt(v___x_322_, v_payloadLen_315_);
if (v___x_323_ == 0)
{
uint8_t v___x_324_;
v___x_324_ = 0;
return v___x_324_;
}
else
{
uint32_t v___x_325_; uint8_t v___x_326_;
v___x_325_ = 16777216;
v___x_326_ = lean_uint32_dec_le(v_payloadLen_315_, v___x_325_);
if (v___x_326_ == 0)
{
uint8_t v___x_327_;
v___x_327_ = 0;
return v___x_327_;
}
else
{
uint64_t v___x_328_; uint8_t v___x_329_;
v___x_328_ = lean_uint32_to_uint64(v_payloadLen_315_);
v___x_329_ = lean_uint64_dec_eq(v_actualBytes_316_, v___x_328_);
if (v___x_329_ == 0)
{
uint8_t v___x_330_;
v___x_330_ = 0;
return v___x_330_;
}
else
{
uint8_t v___x_331_;
v___x_331_ = lean_uint64_dec_eq(v_expectedHash_317_, v_computedHash_318_);
if (v___x_331_ == 0)
{
uint8_t v___x_332_;
v___x_332_ = 0;
return v___x_332_;
}
else
{
uint8_t v___x_333_;
v___x_333_ = 1;
return v___x_333_;
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_cas_digest(uint64_t v_expectedDigest_391_, uint64_t v_computedDigest_392_, uint8_t v_hasPathSep_393_){
_start:
{
uint64_t v___x_394_; uint8_t v___x_395_;
v___x_394_ = 0ULL;
v___x_395_ = lean_uint64_dec_eq(v_expectedDigest_391_, v___x_394_);
if (v___x_395_ == 0)
{
uint8_t v___x_396_;
v___x_396_ = lean_uint64_dec_eq(v_expectedDigest_391_, v_computedDigest_392_);
if (v___x_396_ == 0)
{
uint8_t v___x_397_;
v___x_397_ = 0;
return v___x_397_;
}
else
{
uint8_t v___x_398_; uint8_t v___x_399_;
v___x_398_ = 0;
v___x_399_ = lean_uint8_dec_eq(v_hasPathSep_393_, v___x_398_);
if (v___x_399_ == 0)
{
return v___x_398_;
}
else
{
uint8_t v___x_400_;
v___x_400_ = 1;
return v___x_400_;
}
}
}
else
{
uint8_t v___x_401_;
v___x_401_ = 0;
return v___x_401_;
}
}
}

LEAN_EXPORT uint8_t leansys_check_http_bounds(uint32_t v_numHeaders_410_, uint64_t v_contentLen_411_, uint64_t v_actualBodyLen_412_, uint8_t v_authOk_413_){
_start:
{
uint32_t v___x_414_; uint8_t v___x_415_;
v___x_414_ = 32;
v___x_415_ = lean_uint32_dec_le(v_numHeaders_410_, v___x_414_);
if (v___x_415_ == 0)
{
uint8_t v___x_416_;
v___x_416_ = 0;
return v___x_416_;
}
else
{
uint64_t v___x_417_; uint8_t v___x_418_;
v___x_417_ = 4194304ULL;
v___x_418_ = lean_uint64_dec_le(v_contentLen_411_, v___x_417_);
if (v___x_418_ == 0)
{
uint8_t v___x_419_;
v___x_419_ = 0;
return v___x_419_;
}
else
{
uint8_t v___x_420_;
v___x_420_ = lean_uint64_dec_eq(v_actualBodyLen_412_, v_contentLen_411_);
if (v___x_420_ == 0)
{
uint8_t v___x_421_;
v___x_421_ = 0;
return v___x_421_;
}
else
{
uint8_t v___x_422_; uint8_t v___x_423_;
v___x_422_ = 1;
v___x_423_ = lean_uint8_dec_eq(v_authOk_413_, v___x_422_);
if (v___x_423_ == 0)
{
uint8_t v___x_424_;
v___x_424_ = 0;
return v___x_424_;
}
else
{
return v___x_422_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_jsonl_tape(uint64_t v_keyOff_1297_, uint64_t v_keyLen_1298_, uint64_t v_valOff_1299_, uint64_t v_valLen_1300_, uint64_t v_bufCap_1301_, uint32_t v_depth_1302_){
_start:
{
uint8_t v___x_1303_;
v___x_1303_ = lean_uint64_dec_le(v_keyOff_1297_, v_bufCap_1301_);
if (v___x_1303_ == 0)
{
uint8_t v___x_1304_;
v___x_1304_ = 0;
return v___x_1304_;
}
else
{
uint64_t v___x_1305_; uint8_t v___x_1306_;
v___x_1305_ = lean_uint64_sub(v_bufCap_1301_, v_keyOff_1297_);
v___x_1306_ = lean_uint64_dec_le(v_keyLen_1298_, v___x_1305_);
if (v___x_1306_ == 0)
{
uint8_t v___x_1307_;
v___x_1307_ = 0;
return v___x_1307_;
}
else
{
uint8_t v___x_1308_;
v___x_1308_ = lean_uint64_dec_le(v_valOff_1299_, v_bufCap_1301_);
if (v___x_1308_ == 0)
{
uint8_t v___x_1309_;
v___x_1309_ = 0;
return v___x_1309_;
}
else
{
uint64_t v___x_1310_; uint8_t v___x_1311_;
v___x_1310_ = lean_uint64_sub(v_bufCap_1301_, v_valOff_1299_);
v___x_1311_ = lean_uint64_dec_le(v_valLen_1300_, v___x_1310_);
if (v___x_1311_ == 0)
{
uint8_t v___x_1312_;
v___x_1312_ = 0;
return v___x_1312_;
}
else
{
uint64_t v___x_1313_; uint8_t v___x_1314_;
v___x_1313_ = lean_uint64_add(v_keyOff_1297_, v_keyLen_1298_);
v___x_1314_ = lean_uint64_dec_le(v___x_1313_, v_valOff_1299_);
if (v___x_1314_ == 0)
{
uint8_t v___x_1315_;
v___x_1315_ = 0;
return v___x_1315_;
}
else
{
uint32_t v___x_1316_; uint8_t v___x_1317_;
v___x_1316_ = 64;
v___x_1317_ = lean_uint32_dec_le(v_depth_1302_, v___x_1316_);
if (v___x_1317_ == 0)
{
uint8_t v___x_1318_;
v___x_1318_ = 0;
return v___x_1318_;
}
else
{
uint8_t v___x_1319_;
v___x_1319_ = 1;
return v___x_1319_;
}
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_ring_cursor(uint64_t v_head_1550_, uint64_t v_tail_1551_, uint64_t v_cap_1552_, uint64_t v_msgLen_1553_){
_start:
{
uint64_t v___x_1554_; uint8_t v___x_1555_;
v___x_1554_ = 0ULL;
v___x_1555_ = lean_uint64_dec_lt(v___x_1554_, v_cap_1552_);
if (v___x_1555_ == 0)
{
uint8_t v___x_1556_;
v___x_1556_ = 0;
return v___x_1556_;
}
else
{
uint8_t v___x_1557_;
v___x_1557_ = lean_uint64_dec_le(v_tail_1551_, v_head_1550_);
if (v___x_1557_ == 0)
{
uint8_t v___x_1558_;
v___x_1558_ = 0;
return v___x_1558_;
}
else
{
uint64_t v___x_1559_; uint8_t v___x_1560_;
v___x_1559_ = lean_uint64_sub(v_head_1550_, v_tail_1551_);
v___x_1560_ = lean_uint64_dec_le(v___x_1559_, v_cap_1552_);
if (v___x_1560_ == 0)
{
uint8_t v___x_1561_;
v___x_1561_ = 0;
return v___x_1561_;
}
else
{
uint64_t v___x_1562_; uint8_t v___x_1563_;
v___x_1562_ = lean_uint64_sub(v_cap_1552_, v___x_1559_);
v___x_1563_ = lean_uint64_dec_le(v_msgLen_1553_, v___x_1562_);
if (v___x_1563_ == 0)
{
uint8_t v___x_1564_;
v___x_1564_ = 0;
return v___x_1564_;
}
else
{
uint8_t v___x_1565_;
v___x_1565_ = 1;
return v___x_1565_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_sst_block(uint32_t v_magic_1745_, uint32_t v_numEntries_1746_, uint64_t v_indexOff_1747_, uint64_t v_footerOff_1748_, uint64_t v_fileSize_1749_, uint64_t v_bloomMask_1750_){
_start:
{
uint32_t v___x_1751_; uint8_t v___x_1752_;
v___x_1751_ = 1280529236;
v___x_1752_ = lean_uint32_dec_eq(v_magic_1745_, v___x_1751_);
if (v___x_1752_ == 0)
{
uint8_t v___x_1753_;
v___x_1753_ = 0;
return v___x_1753_;
}
else
{
uint8_t v___x_1754_;
v___x_1754_ = lean_uint64_dec_le(v_indexOff_1747_, v_footerOff_1748_);
if (v___x_1754_ == 0)
{
uint8_t v___x_1755_;
v___x_1755_ = 0;
return v___x_1755_;
}
else
{
uint8_t v___x_1756_;
v___x_1756_ = lean_uint64_dec_le(v_footerOff_1748_, v_fileSize_1749_);
if (v___x_1756_ == 0)
{
uint8_t v___x_1757_;
v___x_1757_ = 0;
return v___x_1757_;
}
else
{
uint32_t v___x_1758_; uint8_t v___x_1759_;
v___x_1758_ = 0;
v___x_1759_ = lean_uint32_dec_eq(v_numEntries_1746_, v___x_1758_);
if (v___x_1759_ == 0)
{
uint64_t v___x_1760_; uint8_t v___x_1761_;
v___x_1760_ = 0ULL;
v___x_1761_ = lean_uint64_dec_eq(v_bloomMask_1750_, v___x_1760_);
if (v___x_1761_ == 0)
{
uint8_t v___x_1762_;
v___x_1762_ = 1;
return v___x_1762_;
}
else
{
uint8_t v___x_1763_;
v___x_1763_ = 0;
return v___x_1763_;
}
}
else
{
uint8_t v___x_1764_;
v___x_1764_ = 1;
return v___x_1764_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_poll_interest(uint32_t v_activeConns_1987_, uint32_t v_maxConns_1988_, uint32_t v_keepAliveReqs_1989_, uint32_t v_maxKeepAlive_1990_, uint32_t v_idleMs_1991_, uint32_t v_maxIdleMs_1992_){
_start:
{
uint8_t v___x_1993_;
v___x_1993_ = lean_uint32_dec_le(v_activeConns_1987_, v_maxConns_1988_);
if (v___x_1993_ == 0)
{
uint8_t v___x_1994_;
v___x_1994_ = 0;
return v___x_1994_;
}
else
{
uint32_t v___x_1995_; uint8_t v___x_1996_;
v___x_1995_ = 1024;
v___x_1996_ = lean_uint32_dec_le(v_maxConns_1988_, v___x_1995_);
if (v___x_1996_ == 0)
{
uint8_t v___x_1997_;
v___x_1997_ = 0;
return v___x_1997_;
}
else
{
uint8_t v___x_1998_;
v___x_1998_ = lean_uint32_dec_lt(v_keepAliveReqs_1989_, v_maxKeepAlive_1990_);
if (v___x_1998_ == 0)
{
uint8_t v___x_1999_;
v___x_1999_ = 0;
return v___x_1999_;
}
else
{
uint8_t v___x_2000_;
v___x_2000_ = lean_uint32_dec_le(v_idleMs_1991_, v_maxIdleMs_1992_);
if (v___x_2000_ == 0)
{
uint8_t v___x_2001_;
v___x_2001_ = 0;
return v___x_2001_;
}
else
{
uint8_t v___x_2002_;
v___x_2002_ = 1;
return v___x_2002_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_rlimit_budget(uint64_t v_rssBytes_2225_, uint64_t v_maxRssBytes_2226_, uint64_t v_elapsedMs_2227_, uint64_t v_timeoutMs_2228_, uint64_t v_pipeBytes_2229_, uint64_t v_maxPipeBytes_2230_){
_start:
{
uint8_t v___x_2231_;
v___x_2231_ = lean_uint64_dec_le(v_rssBytes_2225_, v_maxRssBytes_2226_);
if (v___x_2231_ == 0)
{
uint8_t v___x_2232_;
v___x_2232_ = 0;
return v___x_2232_;
}
else
{
uint8_t v___x_2233_;
v___x_2233_ = lean_uint64_dec_le(v_elapsedMs_2227_, v_timeoutMs_2228_);
if (v___x_2233_ == 0)
{
uint8_t v___x_2234_;
v___x_2234_ = 0;
return v___x_2234_;
}
else
{
uint8_t v___x_2235_;
v___x_2235_ = lean_uint64_dec_le(v_pipeBytes_2229_, v_maxPipeBytes_2230_);
if (v___x_2235_ == 0)
{
uint8_t v___x_2236_;
v___x_2236_ = 0;
return v___x_2236_;
}
else
{
uint8_t v___x_2237_;
v___x_2237_ = 1;
return v___x_2237_;
}
}
}
}
}

LEAN_EXPORT uint64_t leansys_mix64_word(uint64_t v_acc_2453_, uint64_t v_word_2454_){
_start:
{
uint64_t v___x_2455_; uint64_t v___x_2456_; uint64_t v___x_2457_; uint64_t v___x_2458_; uint64_t v_z_2459_; uint64_t v___x_2460_; uint64_t v___x_2461_; uint64_t v___x_2462_; uint64_t v___x_2463_; uint64_t v_z1_2464_; uint64_t v___x_2465_; uint64_t v___x_2466_; uint64_t v___x_2467_;
v___x_2455_ = 11400714819323198485ULL;
v___x_2456_ = lean_uint64_mul(v_word_2454_, v___x_2455_);
v___x_2457_ = lean_uint64_xor(v_acc_2453_, v___x_2456_);
v___x_2458_ = 13787848793156543929ULL;
v_z_2459_ = lean_uint64_mul(v___x_2457_, v___x_2458_);
v___x_2460_ = 30ULL;
v___x_2461_ = lean_uint64_shift_right(v_z_2459_, v___x_2460_);
v___x_2462_ = lean_uint64_xor(v_z_2459_, v___x_2461_);
v___x_2463_ = 10723151780598845931ULL;
v_z1_2464_ = lean_uint64_mul(v___x_2462_, v___x_2463_);
v___x_2465_ = 31ULL;
v___x_2466_ = lean_uint64_shift_right(v_z1_2464_, v___x_2465_);
v___x_2467_ = lean_uint64_xor(v_z1_2464_, v___x_2466_);
return v___x_2467_;
}
}

LEAN_EXPORT uint8_t leansys_verify_composite_key_order(uint64_t v_hiA_2474_, uint64_t v_loA_2475_, uint64_t v_seqA_2476_, uint64_t v_hiB_2477_, uint64_t v_loB_2478_, uint64_t v_seqB_2479_){
_start:
{
uint8_t v___x_2480_;
v___x_2480_ = lean_uint64_dec_lt(v_hiA_2474_, v_hiB_2477_);
if (v___x_2480_ == 0)
{
uint8_t v___x_2481_;
v___x_2481_ = lean_uint64_dec_eq(v_hiA_2474_, v_hiB_2477_);
if (v___x_2481_ == 0)
{
uint8_t v___x_2482_;
v___x_2482_ = 0;
return v___x_2482_;
}
else
{
uint8_t v___x_2483_;
v___x_2483_ = lean_uint64_dec_lt(v_loA_2475_, v_loB_2478_);
if (v___x_2483_ == 0)
{
uint8_t v___x_2484_;
v___x_2484_ = lean_uint64_dec_eq(v_loA_2475_, v_loB_2478_);
if (v___x_2484_ == 0)
{
uint8_t v___x_2485_;
v___x_2485_ = 0;
return v___x_2485_;
}
else
{
uint8_t v___x_2486_;
v___x_2486_ = lean_uint64_dec_le(v_seqA_2476_, v_seqB_2479_);
if (v___x_2486_ == 0)
{
uint8_t v___x_2487_;
v___x_2487_ = 0;
return v___x_2487_;
}
else
{
uint8_t v___x_2488_;
v___x_2488_ = 1;
return v___x_2488_;
}
}
}
else
{
uint8_t v___x_2489_;
v___x_2489_ = 1;
return v___x_2489_;
}
}
}
else
{
uint8_t v___x_2490_;
v___x_2490_ = 1;
return v___x_2490_;
}
}
}

LEAN_EXPORT uint8_t leansys_verify_token_auth(uint8_t v_matchCurrent_2710_, uint8_t v_hasPrev_2711_, uint8_t v_matchPrev_2712_, uint8_t v_scopeOk_2713_, uint64_t v_nowEpoch_2714_, uint64_t v_expiresAt_2715_){
_start:
{
uint8_t v___x_2716_; uint8_t v___x_2722_;
v___x_2716_ = 1;
v___x_2722_ = lean_uint8_dec_eq(v_matchCurrent_2710_, v___x_2716_);
if (v___x_2722_ == 0)
{
uint8_t v___x_2723_;
v___x_2723_ = lean_uint8_dec_eq(v_hasPrev_2711_, v___x_2716_);
if (v___x_2723_ == 0)
{
uint8_t v___x_2724_;
v___x_2724_ = 0;
return v___x_2724_;
}
else
{
uint8_t v___x_2725_;
v___x_2725_ = lean_uint8_dec_eq(v_matchPrev_2712_, v___x_2716_);
if (v___x_2725_ == 0)
{
uint8_t v___x_2726_;
v___x_2726_ = 0;
return v___x_2726_;
}
else
{
goto v___jp_2717_;
}
}
}
else
{
goto v___jp_2717_;
}
v___jp_2717_:
{
uint8_t v___x_2718_;
v___x_2718_ = lean_uint8_dec_eq(v_scopeOk_2713_, v___x_2716_);
if (v___x_2718_ == 0)
{
uint8_t v___x_2719_;
v___x_2719_ = 0;
return v___x_2719_;
}
else
{
uint8_t v___x_2720_;
v___x_2720_ = lean_uint64_dec_lt(v_nowEpoch_2714_, v_expiresAt_2715_);
if (v___x_2720_ == 0)
{
uint8_t v___x_2721_;
v___x_2721_ = 0;
return v___x_2721_;
}
else
{
return v___x_2716_;
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_log_window(uint64_t v_startOff_2953_, uint64_t v_nextOff_2954_, uint64_t v_fileLen_2955_, uint64_t v_maxBytes_2956_){
_start:
{
uint8_t v___x_2957_;
v___x_2957_ = lean_uint64_dec_le(v_startOff_2953_, v_nextOff_2954_);
if (v___x_2957_ == 0)
{
uint8_t v___x_2958_;
v___x_2958_ = 0;
return v___x_2958_;
}
else
{
uint8_t v___x_2959_;
v___x_2959_ = lean_uint64_dec_le(v_nextOff_2954_, v_fileLen_2955_);
if (v___x_2959_ == 0)
{
uint8_t v___x_2960_;
v___x_2960_ = 0;
return v___x_2960_;
}
else
{
uint64_t v___x_2961_; uint8_t v___x_2962_;
v___x_2961_ = lean_uint64_sub(v_nextOff_2954_, v_startOff_2953_);
v___x_2962_ = lean_uint64_dec_le(v___x_2961_, v_maxBytes_2956_);
if (v___x_2962_ == 0)
{
uint8_t v___x_2963_;
v___x_2963_ = 0;
return v___x_2963_;
}
else
{
uint64_t v___x_2964_; uint8_t v___x_2965_;
v___x_2964_ = 262144ULL;
v___x_2965_ = lean_uint64_dec_le(v_maxBytes_2956_, v___x_2964_);
if (v___x_2965_ == 0)
{
uint8_t v___x_2966_;
v___x_2966_ = 0;
return v___x_2966_;
}
else
{
uint8_t v___x_2967_;
v___x_2967_ = 1;
return v___x_2967_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_jsonrpc_frame(uint8_t v_hasV2_3144_, uint8_t v_hasId_3145_, uint32_t v_methodLen_3146_, uint64_t v_payloadLen_3147_){
_start:
{
uint8_t v___x_3148_; uint8_t v___x_3149_;
v___x_3148_ = 1;
v___x_3149_ = lean_uint8_dec_eq(v_hasV2_3144_, v___x_3148_);
if (v___x_3149_ == 0)
{
uint8_t v___x_3150_;
v___x_3150_ = 0;
return v___x_3150_;
}
else
{
uint8_t v___x_3151_;
v___x_3151_ = lean_uint8_dec_le(v_hasId_3145_, v___x_3148_);
if (v___x_3151_ == 0)
{
uint8_t v___x_3152_;
v___x_3152_ = 0;
return v___x_3152_;
}
else
{
uint32_t v___x_3153_; uint8_t v___x_3154_;
v___x_3153_ = 0;
v___x_3154_ = lean_uint32_dec_lt(v___x_3153_, v_methodLen_3146_);
if (v___x_3154_ == 0)
{
uint8_t v___x_3155_;
v___x_3155_ = 0;
return v___x_3155_;
}
else
{
uint32_t v___x_3156_; uint8_t v___x_3157_;
v___x_3156_ = 128;
v___x_3157_ = lean_uint32_dec_le(v_methodLen_3146_, v___x_3156_);
if (v___x_3157_ == 0)
{
uint8_t v___x_3158_;
v___x_3158_ = 0;
return v___x_3158_;
}
else
{
uint64_t v___x_3159_; uint8_t v___x_3160_;
v___x_3159_ = 4194304ULL;
v___x_3160_ = lean_uint64_dec_le(v_payloadLen_3147_, v___x_3159_);
if (v___x_3160_ == 0)
{
uint8_t v___x_3161_;
v___x_3161_ = 0;
return v___x_3161_;
}
else
{
return v___x_3148_;
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_gate_admit(uint8_t v_noSorryAx_3342_, uint8_t v_statementPinned_3343_, uint8_t v_certVerified_3344_){
_start:
{
uint8_t v___x_3345_; uint8_t v___x_3346_;
v___x_3345_ = 1;
v___x_3346_ = lean_uint8_dec_eq(v_noSorryAx_3342_, v___x_3345_);
if (v___x_3346_ == 0)
{
uint8_t v___x_3347_;
v___x_3347_ = 0;
return v___x_3347_;
}
else
{
uint8_t v___x_3348_;
v___x_3348_ = lean_uint8_dec_eq(v_statementPinned_3343_, v___x_3345_);
if (v___x_3348_ == 0)
{
uint8_t v___x_3349_;
v___x_3349_ = 0;
return v___x_3349_;
}
else
{
uint8_t v___x_3350_;
v___x_3350_ = lean_uint8_dec_eq(v_certVerified_3344_, v___x_3345_);
if (v___x_3350_ == 0)
{
uint8_t v___x_3351_;
v___x_3351_ = 0;
return v___x_3351_;
}
else
{
return v___x_3345_;
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_mmap_seqlock(uint32_t v_magic_3504_, uint32_t v_schemaVersion_3505_, uint32_t v_expectedVersion_3506_, uint64_t v_seqBefore_3507_, uint64_t v_seqAfter_3508_, uint64_t v_writerEpoch_3509_, uint64_t v_minEpoch_3510_, uint64_t v_payloadLen_3511_, uint64_t v_ringCap_3512_){
_start:
{
uint32_t v___x_3513_; uint8_t v___x_3514_;
v___x_3513_ = 1280527693;
v___x_3514_ = lean_uint32_dec_eq(v_magic_3504_, v___x_3513_);
if (v___x_3514_ == 0)
{
uint8_t v___x_3515_;
v___x_3515_ = 0;
return v___x_3515_;
}
else
{
uint8_t v___x_3516_;
v___x_3516_ = lean_uint32_dec_eq(v_schemaVersion_3505_, v_expectedVersion_3506_);
if (v___x_3516_ == 0)
{
uint8_t v___x_3517_;
v___x_3517_ = 0;
return v___x_3517_;
}
else
{
uint8_t v___x_3518_;
v___x_3518_ = lean_uint64_dec_eq(v_seqBefore_3507_, v_seqAfter_3508_);
if (v___x_3518_ == 0)
{
uint8_t v___x_3519_;
v___x_3519_ = 0;
return v___x_3519_;
}
else
{
uint64_t v___x_3520_; uint64_t v___x_3521_; uint64_t v___x_3522_; uint8_t v___x_3523_;
v___x_3520_ = 2ULL;
v___x_3521_ = lean_uint64_mod(v_seqBefore_3507_, v___x_3520_);
v___x_3522_ = 0ULL;
v___x_3523_ = lean_uint64_dec_eq(v___x_3521_, v___x_3522_);
if (v___x_3523_ == 0)
{
uint8_t v___x_3524_;
v___x_3524_ = 0;
return v___x_3524_;
}
else
{
uint8_t v___x_3525_;
v___x_3525_ = lean_uint64_dec_le(v_minEpoch_3510_, v_writerEpoch_3509_);
if (v___x_3525_ == 0)
{
uint8_t v___x_3526_;
v___x_3526_ = 0;
return v___x_3526_;
}
else
{
uint8_t v___x_3527_;
v___x_3527_ = lean_uint64_dec_le(v_payloadLen_3511_, v_ringCap_3512_);
if (v___x_3527_ == 0)
{
uint8_t v___x_3528_;
v___x_3528_ = 0;
return v___x_3528_;
}
else
{
uint8_t v___x_3529_;
v___x_3529_ = 1;
return v___x_3529_;
}
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_proc_stat_fields(uint64_t v_commOpenIdx_3905_, uint64_t v_commCloseIdx_3906_, uint64_t v_totalLen_3907_, uint64_t v_minFieldsAfterComm_3908_, uint64_t v_actualFields_3909_){
_start:
{
uint8_t v___x_3910_;
v___x_3910_ = lean_uint64_dec_lt(v_commOpenIdx_3905_, v_commCloseIdx_3906_);
if (v___x_3910_ == 0)
{
uint8_t v___x_3911_;
v___x_3911_ = 0;
return v___x_3911_;
}
else
{
uint64_t v___x_3912_; uint64_t v___x_3913_; uint8_t v___x_3914_;
v___x_3912_ = 2ULL;
v___x_3913_ = lean_uint64_add(v_commCloseIdx_3906_, v___x_3912_);
v___x_3914_ = lean_uint64_dec_le(v___x_3913_, v_totalLen_3907_);
if (v___x_3914_ == 0)
{
uint8_t v___x_3915_;
v___x_3915_ = 0;
return v___x_3915_;
}
else
{
uint8_t v___x_3916_;
v___x_3916_ = lean_uint64_dec_le(v_minFieldsAfterComm_3908_, v_actualFields_3909_);
if (v___x_3916_ == 0)
{
uint8_t v___x_3917_;
v___x_3917_ = 0;
return v___x_3917_;
}
else
{
uint8_t v___x_3918_;
v___x_3918_ = 1;
return v___x_3918_;
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_sse_frame_scan(uint64_t v_frameOff_4174_, uint64_t v_frameLen_4175_, uint64_t v_chunkLen_4176_, uint8_t v_fieldKind_4177_, uint8_t v_nextByte_4178_, uint8_t v_lastByte_4179_){
_start:
{
uint64_t v___x_4185_; uint8_t v___x_4186_;
v___x_4185_ = 0ULL;
v___x_4186_ = lean_uint64_dec_lt(v___x_4185_, v_frameLen_4175_);
if (v___x_4186_ == 0)
{
uint8_t v___x_4187_;
v___x_4187_ = 0;
return v___x_4187_;
}
else
{
uint8_t v___x_4188_;
v___x_4188_ = lean_uint64_dec_le(v_frameOff_4174_, v_chunkLen_4176_);
if (v___x_4188_ == 0)
{
uint8_t v___x_4189_;
v___x_4189_ = 0;
return v___x_4189_;
}
else
{
uint64_t v___x_4190_; uint8_t v___x_4191_;
v___x_4190_ = lean_uint64_sub(v_chunkLen_4176_, v_frameOff_4174_);
v___x_4191_ = lean_uint64_dec_le(v_frameLen_4175_, v___x_4190_);
if (v___x_4191_ == 0)
{
uint8_t v___x_4192_;
v___x_4192_ = 0;
return v___x_4192_;
}
else
{
uint8_t v___x_4193_; uint8_t v___x_4194_;
v___x_4193_ = 1;
v___x_4194_ = lean_uint8_dec_le(v___x_4193_, v_fieldKind_4177_);
if (v___x_4194_ == 0)
{
uint8_t v___x_4195_;
v___x_4195_ = 0;
return v___x_4195_;
}
else
{
uint8_t v___x_4196_; uint8_t v___x_4197_;
v___x_4196_ = 4;
v___x_4197_ = lean_uint8_dec_le(v_fieldKind_4177_, v___x_4196_);
if (v___x_4197_ == 0)
{
uint8_t v___x_4198_;
v___x_4198_ = 0;
return v___x_4198_;
}
else
{
uint8_t v___x_4199_; uint8_t v___x_4200_;
v___x_4199_ = 128;
v___x_4200_ = lean_uint8_dec_lt(v_nextByte_4178_, v___x_4199_);
if (v___x_4200_ == 0)
{
uint8_t v___x_4201_; uint8_t v___x_4202_;
v___x_4201_ = 191;
v___x_4202_ = lean_uint8_dec_lt(v___x_4201_, v_nextByte_4178_);
if (v___x_4202_ == 0)
{
uint8_t v___x_4203_;
v___x_4203_ = 0;
return v___x_4203_;
}
else
{
goto v___jp_4180_;
}
}
else
{
goto v___jp_4180_;
}
}
}
}
}
}
v___jp_4180_:
{
uint8_t v___x_4181_; uint8_t v___x_4182_;
v___x_4181_ = 192;
v___x_4182_ = lean_uint8_dec_lt(v_lastByte_4179_, v___x_4181_);
if (v___x_4182_ == 0)
{
uint8_t v___x_4183_;
v___x_4183_ = 0;
return v___x_4183_;
}
else
{
uint8_t v___x_4184_;
v___x_4184_ = 1;
return v___x_4184_;
}
}
}
}

LEAN_EXPORT uint8_t leansys_gfm_pipe_scan(uint64_t v_rowOff_4447_, uint64_t v_rowLen_4448_, uint64_t v_bufLen_4449_, uint32_t v_colCount_4450_, uint32_t v_sepCols_4451_, uint8_t v_unterminatedEscape_4452_){
_start:
{
uint64_t v___x_4453_; uint8_t v___x_4454_;
v___x_4453_ = 0ULL;
v___x_4454_ = lean_uint64_dec_lt(v___x_4453_, v_rowLen_4448_);
if (v___x_4454_ == 0)
{
uint8_t v___x_4455_;
v___x_4455_ = 0;
return v___x_4455_;
}
else
{
uint8_t v___x_4456_;
v___x_4456_ = lean_uint64_dec_le(v_rowOff_4447_, v_bufLen_4449_);
if (v___x_4456_ == 0)
{
uint8_t v___x_4457_;
v___x_4457_ = 0;
return v___x_4457_;
}
else
{
uint64_t v___x_4458_; uint8_t v___x_4459_;
v___x_4458_ = lean_uint64_sub(v_bufLen_4449_, v_rowOff_4447_);
v___x_4459_ = lean_uint64_dec_le(v_rowLen_4448_, v___x_4458_);
if (v___x_4459_ == 0)
{
uint8_t v___x_4460_;
v___x_4460_ = 0;
return v___x_4460_;
}
else
{
uint32_t v___x_4461_; uint8_t v___x_4462_;
v___x_4461_ = 0;
v___x_4462_ = lean_uint32_dec_lt(v___x_4461_, v_colCount_4450_);
if (v___x_4462_ == 0)
{
uint8_t v___x_4463_;
v___x_4463_ = 0;
return v___x_4463_;
}
else
{
uint32_t v___x_4464_; uint8_t v___x_4465_;
v___x_4464_ = 64;
v___x_4465_ = lean_uint32_dec_le(v_colCount_4450_, v___x_4464_);
if (v___x_4465_ == 0)
{
uint8_t v___x_4466_;
v___x_4466_ = 0;
return v___x_4466_;
}
else
{
uint8_t v___x_4467_;
v___x_4467_ = lean_uint32_dec_eq(v_colCount_4450_, v_sepCols_4451_);
if (v___x_4467_ == 0)
{
uint8_t v___x_4468_;
v___x_4468_ = 0;
return v___x_4468_;
}
else
{
uint8_t v___x_4469_; uint8_t v___x_4470_;
v___x_4469_ = 0;
v___x_4470_ = lean_uint8_dec_eq(v_unterminatedEscape_4452_, v___x_4469_);
if (v___x_4470_ == 0)
{
return v___x_4469_;
}
else
{
uint8_t v___x_4471_;
v___x_4471_ = 1;
return v___x_4471_;
}
}
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_tag_scan(uint64_t v_tagOff_4705_, uint64_t v_tagLen_4706_, uint64_t v_attrOff_4707_, uint64_t v_attrLen_4708_, uint64_t v_bufLen_4709_, uint8_t v_tagKind_4710_){
_start:
{
uint64_t v___x_4711_; uint8_t v___x_4712_;
v___x_4711_ = 0ULL;
v___x_4712_ = lean_uint64_dec_lt(v___x_4711_, v_tagLen_4706_);
if (v___x_4712_ == 0)
{
uint8_t v___x_4713_;
v___x_4713_ = 0;
return v___x_4713_;
}
else
{
uint8_t v___x_4714_;
v___x_4714_ = lean_uint64_dec_le(v_tagOff_4705_, v_bufLen_4709_);
if (v___x_4714_ == 0)
{
uint8_t v___x_4715_;
v___x_4715_ = 0;
return v___x_4715_;
}
else
{
uint64_t v___x_4716_; uint8_t v___x_4717_;
v___x_4716_ = lean_uint64_sub(v_bufLen_4709_, v_tagOff_4705_);
v___x_4717_ = lean_uint64_dec_le(v_tagLen_4706_, v___x_4716_);
if (v___x_4717_ == 0)
{
uint8_t v___x_4718_;
v___x_4718_ = 0;
return v___x_4718_;
}
else
{
uint8_t v___x_4719_;
v___x_4719_ = lean_uint64_dec_le(v_tagOff_4705_, v_attrOff_4707_);
if (v___x_4719_ == 0)
{
uint8_t v___x_4720_;
v___x_4720_ = 0;
return v___x_4720_;
}
else
{
uint64_t v___x_4721_; uint8_t v___x_4722_;
v___x_4721_ = lean_uint64_sub(v_attrOff_4707_, v_tagOff_4705_);
v___x_4722_ = lean_uint64_dec_le(v___x_4721_, v_tagLen_4706_);
if (v___x_4722_ == 0)
{
uint8_t v___x_4723_;
v___x_4723_ = 0;
return v___x_4723_;
}
else
{
uint64_t v___x_4724_; uint8_t v___x_4725_;
v___x_4724_ = lean_uint64_sub(v_tagLen_4706_, v___x_4721_);
v___x_4725_ = lean_uint64_dec_le(v_attrLen_4708_, v___x_4724_);
if (v___x_4725_ == 0)
{
uint8_t v___x_4726_;
v___x_4726_ = 0;
return v___x_4726_;
}
else
{
uint8_t v___x_4727_; uint8_t v___x_4728_;
v___x_4727_ = 1;
v___x_4728_ = lean_uint8_dec_le(v___x_4727_, v_tagKind_4710_);
if (v___x_4728_ == 0)
{
uint8_t v___x_4729_;
v___x_4729_ = 0;
return v___x_4729_;
}
else
{
uint8_t v___x_4730_; uint8_t v___x_4731_;
v___x_4730_ = 3;
v___x_4731_ = lean_uint8_dec_le(v_tagKind_4710_, v___x_4730_);
if (v___x_4731_ == 0)
{
uint8_t v___x_4732_;
v___x_4732_ = 0;
return v___x_4732_;
}
else
{
return v___x_4727_;
}
}
}
}
}
}
}
}
}
}

LEAN_EXPORT uint64_t leansys_transcript_index(uint64_t v_turnOff_4941_, uint64_t v_turnLen_4942_, uint64_t v_bufLen_4943_, uint64_t v_prevDigest_4944_, uint64_t v_blockHash_4945_){
_start:
{
uint64_t v___x_4946_; uint8_t v___x_4947_;
v___x_4946_ = 0ULL;
v___x_4947_ = lean_uint64_dec_lt(v___x_4946_, v_turnLen_4942_);
if (v___x_4947_ == 0)
{
return v___x_4946_;
}
else
{
uint8_t v___x_4948_;
v___x_4948_ = lean_uint64_dec_le(v_turnOff_4941_, v_bufLen_4943_);
if (v___x_4948_ == 0)
{
return v___x_4946_;
}
else
{
uint64_t v___x_4949_; uint8_t v___x_4950_;
v___x_4949_ = lean_uint64_sub(v_bufLen_4943_, v_turnOff_4941_);
v___x_4950_ = lean_uint64_dec_le(v_turnLen_4942_, v___x_4949_);
if (v___x_4950_ == 0)
{
return v___x_4946_;
}
else
{
uint64_t v___x_4951_; uint64_t v___x_4952_; uint64_t v___x_4953_; uint64_t v___x_4954_; uint64_t v___x_4955_; uint64_t v_z_4956_; uint64_t v___x_4957_; uint64_t v___x_4958_; uint64_t v___x_4959_; uint64_t v___x_4960_; uint64_t v_z1_4961_; uint64_t v___x_4962_; uint64_t v___x_4963_; uint64_t v_mixed_4964_; uint8_t v___x_4965_;
v___x_4951_ = lean_uint64_xor(v_prevDigest_4944_, v_turnLen_4942_);
v___x_4952_ = 11400714819323198485ULL;
v___x_4953_ = lean_uint64_mul(v_blockHash_4945_, v___x_4952_);
v___x_4954_ = lean_uint64_xor(v___x_4951_, v___x_4953_);
v___x_4955_ = 13787848793156543929ULL;
v_z_4956_ = lean_uint64_mul(v___x_4954_, v___x_4955_);
v___x_4957_ = 30ULL;
v___x_4958_ = lean_uint64_shift_right(v_z_4956_, v___x_4957_);
v___x_4959_ = lean_uint64_xor(v_z_4956_, v___x_4958_);
v___x_4960_ = 10723151780598845931ULL;
v_z1_4961_ = lean_uint64_mul(v___x_4959_, v___x_4960_);
v___x_4962_ = 31ULL;
v___x_4963_ = lean_uint64_shift_right(v_z1_4961_, v___x_4962_);
v_mixed_4964_ = lean_uint64_xor(v_z1_4961_, v___x_4963_);
v___x_4965_ = lean_uint64_dec_eq(v_mixed_4964_, v___x_4946_);
if (v___x_4965_ == 0)
{
return v_mixed_4964_;
}
else
{
uint64_t v___x_4966_;
v___x_4966_ = 1ULL;
return v___x_4966_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_par_chunk(uint64_t v_chunkStart_5144_, uint64_t v_chunkEnd_5145_, uint64_t v_totalLen_5146_, uint64_t v_minGrain_5147_){
_start:
{
uint8_t v___x_5148_;
v___x_5148_ = lean_uint64_dec_lt(v_chunkStart_5144_, v_chunkEnd_5145_);
if (v___x_5148_ == 0)
{
uint8_t v___x_5149_;
v___x_5149_ = 0;
return v___x_5149_;
}
else
{
uint8_t v___x_5150_;
v___x_5150_ = lean_uint64_dec_le(v_chunkEnd_5145_, v_totalLen_5146_);
if (v___x_5150_ == 0)
{
uint8_t v___x_5151_;
v___x_5151_ = 0;
return v___x_5151_;
}
else
{
uint64_t v___x_5152_; uint8_t v___x_5153_;
v___x_5152_ = lean_uint64_sub(v_chunkEnd_5145_, v_chunkStart_5144_);
v___x_5153_ = lean_uint64_dec_le(v_minGrain_5147_, v___x_5152_);
if (v___x_5153_ == 0)
{
uint8_t v___x_5154_;
v___x_5154_ = lean_uint64_dec_eq(v_chunkEnd_5145_, v_totalLen_5146_);
if (v___x_5154_ == 0)
{
uint8_t v___x_5155_;
v___x_5155_ = 0;
return v___x_5155_;
}
else
{
uint8_t v___x_5156_;
v___x_5156_ = 1;
return v___x_5156_;
}
}
else
{
uint8_t v___x_5157_;
v___x_5157_ = 1;
return v___x_5157_;
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_arena_disjoint(uint64_t v_offA_5325_, uint64_t v_lenA_5326_, uint64_t v_offB_5327_, uint64_t v_lenB_5328_, uint64_t v_arenaCap_5329_){
_start:
{
uint8_t v___x_5330_;
v___x_5330_ = lean_uint64_dec_le(v_offA_5325_, v_arenaCap_5329_);
if (v___x_5330_ == 0)
{
uint8_t v___x_5331_;
v___x_5331_ = 0;
return v___x_5331_;
}
else
{
uint64_t v___x_5332_; uint8_t v___x_5333_;
v___x_5332_ = lean_uint64_sub(v_arenaCap_5329_, v_offA_5325_);
v___x_5333_ = lean_uint64_dec_le(v_lenA_5326_, v___x_5332_);
if (v___x_5333_ == 0)
{
uint8_t v___x_5334_;
v___x_5334_ = 0;
return v___x_5334_;
}
else
{
uint8_t v___x_5335_;
v___x_5335_ = lean_uint64_dec_le(v_offB_5327_, v_arenaCap_5329_);
if (v___x_5335_ == 0)
{
uint8_t v___x_5336_;
v___x_5336_ = 0;
return v___x_5336_;
}
else
{
uint64_t v___x_5337_; uint8_t v___x_5338_;
v___x_5337_ = lean_uint64_sub(v_arenaCap_5329_, v_offB_5327_);
v___x_5338_ = lean_uint64_dec_le(v_lenB_5328_, v___x_5337_);
if (v___x_5338_ == 0)
{
uint8_t v___x_5339_;
v___x_5339_ = 0;
return v___x_5339_;
}
else
{
uint64_t v___x_5340_; uint8_t v___x_5341_;
v___x_5340_ = lean_uint64_add(v_offA_5325_, v_lenA_5326_);
v___x_5341_ = lean_uint64_dec_le(v___x_5340_, v_offB_5327_);
if (v___x_5341_ == 0)
{
uint64_t v___x_5342_; uint8_t v___x_5343_;
v___x_5342_ = lean_uint64_add(v_offB_5327_, v_lenB_5328_);
v___x_5343_ = lean_uint64_dec_le(v___x_5342_, v_offA_5325_);
if (v___x_5343_ == 0)
{
uint8_t v___x_5344_;
v___x_5344_ = 0;
return v___x_5344_;
}
else
{
uint8_t v___x_5345_;
v___x_5345_ = 1;
return v___x_5345_;
}
}
else
{
uint8_t v___x_5346_;
v___x_5346_ = 1;
return v___x_5346_;
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_snapshot_visibility(uint64_t v_entrySeq_5542_, uint64_t v_maxSnapshotSeq_5543_, uint8_t v_isTombstone_5544_){
_start:
{
uint8_t v___x_5545_;
v___x_5545_ = lean_uint64_dec_le(v_entrySeq_5542_, v_maxSnapshotSeq_5543_);
if (v___x_5545_ == 0)
{
uint8_t v___x_5546_;
v___x_5546_ = 0;
return v___x_5546_;
}
else
{
uint8_t v___x_5547_; uint8_t v___x_5548_;
v___x_5547_ = 0;
v___x_5548_ = lean_uint8_dec_eq(v_isTombstone_5544_, v___x_5547_);
if (v___x_5548_ == 0)
{
return v___x_5547_;
}
else
{
uint8_t v___x_5549_;
v___x_5549_ = 1;
return v___x_5549_;
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_http_route_match(uint8_t v_methodMatch_5696_, uint8_t v_pathMatch_5697_, uint32_t v_routeIdx_5698_, uint32_t v_routeCount_5699_){
_start:
{
uint8_t v___x_5700_; uint8_t v___x_5701_;
v___x_5700_ = 1;
v___x_5701_ = lean_uint8_dec_eq(v_methodMatch_5696_, v___x_5700_);
if (v___x_5701_ == 0)
{
uint8_t v___x_5702_;
v___x_5702_ = 0;
return v___x_5702_;
}
else
{
uint8_t v___x_5703_;
v___x_5703_ = lean_uint8_dec_eq(v_pathMatch_5697_, v___x_5700_);
if (v___x_5703_ == 0)
{
uint8_t v___x_5704_;
v___x_5704_ = 0;
return v___x_5704_;
}
else
{
uint8_t v___x_5705_;
v___x_5705_ = lean_uint32_dec_lt(v_routeIdx_5698_, v_routeCount_5699_);
if (v___x_5705_ == 0)
{
uint8_t v___x_5706_;
v___x_5706_ = 0;
return v___x_5706_;
}
else
{
uint32_t v___x_5707_; uint8_t v___x_5708_;
v___x_5707_ = 64;
v___x_5708_ = lean_uint32_dec_le(v_routeCount_5699_, v___x_5707_);
if (v___x_5708_ == 0)
{
uint8_t v___x_5709_;
v___x_5709_ = 0;
return v___x_5709_;
}
else
{
return v___x_5700_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_counterexample_triage(uint8_t v_hasViolation_5871_, uint8_t v_hasMissingHypHint_5872_, uint8_t v_refDisagreesWithCandidate_5873_, uint8_t v_triageClass_5874_){
_start:
{
uint8_t v___x_5875_; uint8_t v___x_5888_;
v___x_5875_ = 1;
v___x_5888_ = lean_uint8_dec_eq(v_hasViolation_5871_, v___x_5875_);
if (v___x_5888_ == 0)
{
uint8_t v___x_5889_;
v___x_5889_ = 0;
return v___x_5889_;
}
else
{
uint8_t v___x_5890_;
v___x_5890_ = lean_uint8_dec_eq(v_hasMissingHypHint_5872_, v___x_5875_);
if (v___x_5890_ == 0)
{
goto v___jp_5882_;
}
else
{
uint8_t v___x_5891_;
v___x_5891_ = lean_uint8_dec_eq(v_triageClass_5874_, v___x_5875_);
if (v___x_5891_ == 0)
{
goto v___jp_5882_;
}
else
{
return v___x_5875_;
}
}
}
v___jp_5876_:
{
uint8_t v___x_5877_; uint8_t v___x_5878_;
v___x_5877_ = 0;
v___x_5878_ = lean_uint8_dec_eq(v_hasMissingHypHint_5872_, v___x_5877_);
if (v___x_5878_ == 0)
{
return v___x_5877_;
}
else
{
uint8_t v___x_5879_;
v___x_5879_ = lean_uint8_dec_eq(v_refDisagreesWithCandidate_5873_, v___x_5877_);
if (v___x_5879_ == 0)
{
return v___x_5877_;
}
else
{
uint8_t v___x_5880_; uint8_t v___x_5881_;
v___x_5880_ = 3;
v___x_5881_ = lean_uint8_dec_eq(v_triageClass_5874_, v___x_5880_);
if (v___x_5881_ == 0)
{
return v___x_5877_;
}
else
{
return v___x_5875_;
}
}
}
}
v___jp_5882_:
{
uint8_t v___x_5883_; uint8_t v___x_5884_;
v___x_5883_ = 0;
v___x_5884_ = lean_uint8_dec_eq(v_hasMissingHypHint_5872_, v___x_5883_);
if (v___x_5884_ == 0)
{
goto v___jp_5876_;
}
else
{
uint8_t v___x_5885_;
v___x_5885_ = lean_uint8_dec_eq(v_refDisagreesWithCandidate_5873_, v___x_5875_);
if (v___x_5885_ == 0)
{
goto v___jp_5876_;
}
else
{
uint8_t v___x_5886_; uint8_t v___x_5887_;
v___x_5886_ = 2;
v___x_5887_ = lean_uint8_dec_eq(v_triageClass_5874_, v___x_5886_);
if (v___x_5887_ == 0)
{
goto v___jp_5876_;
}
else
{
return v___x_5875_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_dag_wave_step(uint64_t v_inDegreeSum_6068_, uint64_t v_waveSize_6069_, uint64_t v_completedTasks_6070_, uint64_t v_totalTasks_6071_, uint64_t v_activeWorkers_6072_, uint64_t v_maxWorkers_6073_){
_start:
{
uint64_t v___x_6074_; uint8_t v___x_6075_;
v___x_6074_ = 0ULL;
v___x_6075_ = lean_uint64_dec_eq(v_inDegreeSum_6068_, v___x_6074_);
if (v___x_6075_ == 0)
{
uint8_t v___x_6076_;
v___x_6076_ = 0;
return v___x_6076_;
}
else
{
uint8_t v___x_6077_;
v___x_6077_ = lean_uint64_dec_lt(v___x_6074_, v_waveSize_6069_);
if (v___x_6077_ == 0)
{
uint8_t v___x_6078_;
v___x_6078_ = 0;
return v___x_6078_;
}
else
{
uint8_t v___x_6079_;
v___x_6079_ = lean_uint64_dec_le(v_completedTasks_6070_, v_totalTasks_6071_);
if (v___x_6079_ == 0)
{
uint8_t v___x_6080_;
v___x_6080_ = 0;
return v___x_6080_;
}
else
{
uint64_t v___x_6081_; uint8_t v___x_6082_;
v___x_6081_ = lean_uint64_sub(v_totalTasks_6071_, v_completedTasks_6070_);
v___x_6082_ = lean_uint64_dec_le(v_waveSize_6069_, v___x_6081_);
if (v___x_6082_ == 0)
{
uint8_t v___x_6083_;
v___x_6083_ = 0;
return v___x_6083_;
}
else
{
uint8_t v___x_6084_;
v___x_6084_ = lean_uint64_dec_lt(v___x_6074_, v_activeWorkers_6072_);
if (v___x_6084_ == 0)
{
uint8_t v___x_6085_;
v___x_6085_ = 0;
return v___x_6085_;
}
else
{
uint8_t v___x_6086_;
v___x_6086_ = lean_uint64_dec_le(v_activeWorkers_6072_, v_maxWorkers_6073_);
if (v___x_6086_ == 0)
{
uint8_t v___x_6087_;
v___x_6087_ = 0;
return v___x_6087_;
}
else
{
uint8_t v___x_6088_;
v___x_6088_ = 1;
return v___x_6088_;
}
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_ios_jetsam_budget(uint64_t v_dirtyRssBytes_6281_, uint64_t v_allocBytes_6282_, uint64_t v_maxJetsamBytes_6283_, uint64_t v_pageAlignMask_6284_, uint8_t v_isAppExtension_6285_){
_start:
{
uint64_t v___x_6286_; uint8_t v___x_6287_;
v___x_6286_ = 0ULL;
v___x_6287_ = lean_uint64_dec_lt(v___x_6286_, v_allocBytes_6282_);
if (v___x_6287_ == 0)
{
uint8_t v___x_6288_;
v___x_6288_ = 0;
return v___x_6288_;
}
else
{
uint64_t v___x_6289_; uint8_t v___x_6290_;
v___x_6289_ = 16383ULL;
v___x_6290_ = lean_uint64_dec_eq(v_pageAlignMask_6284_, v___x_6289_);
if (v___x_6290_ == 0)
{
uint8_t v___x_6291_;
v___x_6291_ = 0;
return v___x_6291_;
}
else
{
uint8_t v___x_6292_;
v___x_6292_ = lean_uint64_dec_le(v_dirtyRssBytes_6281_, v_maxJetsamBytes_6283_);
if (v___x_6292_ == 0)
{
uint8_t v___x_6293_;
v___x_6293_ = 0;
return v___x_6293_;
}
else
{
uint64_t v___x_6294_; uint8_t v___x_6295_;
v___x_6294_ = lean_uint64_sub(v_maxJetsamBytes_6283_, v_dirtyRssBytes_6281_);
v___x_6295_ = lean_uint64_dec_le(v_allocBytes_6282_, v___x_6294_);
if (v___x_6295_ == 0)
{
uint8_t v___x_6296_;
v___x_6296_ = 0;
return v___x_6296_;
}
else
{
uint8_t v___x_6297_; uint8_t v___x_6298_;
v___x_6297_ = 1;
v___x_6298_ = lean_uint8_dec_le(v_isAppExtension_6285_, v___x_6297_);
if (v___x_6298_ == 0)
{
uint8_t v___x_6299_;
v___x_6299_ = 0;
return v___x_6299_;
}
else
{
uint8_t v___x_6300_; uint8_t v___x_6301_;
v___x_6300_ = 0;
v___x_6301_ = lean_uint8_dec_eq(v_isAppExtension_6285_, v___x_6300_);
if (v___x_6301_ == 0)
{
uint64_t v___x_6302_; uint8_t v___x_6303_;
v___x_6302_ = 25165824ULL;
v___x_6303_ = lean_uint64_dec_le(v_maxJetsamBytes_6283_, v___x_6302_);
if (v___x_6303_ == 0)
{
return v___x_6300_;
}
else
{
return v___x_6297_;
}
}
else
{
return v___x_6297_;
}
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_worker_budget(uint64_t v_activeWorkers_6496_, uint64_t v_maxWorkers_6497_, uint64_t v_microChunks_6498_, uint64_t v_totalLen_6499_, uint8_t v_topologyKind_6500_){
_start:
{
uint64_t v___x_6509_; uint8_t v___x_6510_;
v___x_6509_ = 0ULL;
v___x_6510_ = lean_uint64_dec_lt(v___x_6509_, v_activeWorkers_6496_);
if (v___x_6510_ == 0)
{
uint8_t v___x_6511_;
v___x_6511_ = 0;
return v___x_6511_;
}
else
{
uint8_t v___x_6512_;
v___x_6512_ = lean_uint64_dec_le(v_activeWorkers_6496_, v_maxWorkers_6497_);
if (v___x_6512_ == 0)
{
uint8_t v___x_6513_;
v___x_6513_ = 0;
return v___x_6513_;
}
else
{
uint64_t v___x_6514_; uint8_t v___x_6515_;
v___x_6514_ = 64ULL;
v___x_6515_ = lean_uint64_dec_le(v_maxWorkers_6497_, v___x_6514_);
if (v___x_6515_ == 0)
{
uint8_t v___x_6516_;
v___x_6516_ = 0;
return v___x_6516_;
}
else
{
uint8_t v___x_6517_;
v___x_6517_ = lean_uint64_dec_lt(v___x_6509_, v_totalLen_6499_);
if (v___x_6517_ == 0)
{
uint8_t v___x_6518_;
v___x_6518_ = 0;
return v___x_6518_;
}
else
{
uint8_t v___x_6519_;
v___x_6519_ = lean_uint64_dec_le(v_activeWorkers_6496_, v_microChunks_6498_);
if (v___x_6519_ == 0)
{
uint8_t v___x_6520_;
v___x_6520_ = 0;
return v___x_6520_;
}
else
{
uint64_t v___x_6521_; uint64_t v___x_6522_; uint8_t v___x_6523_;
v___x_6521_ = 3ULL;
v___x_6522_ = lean_uint64_shift_left(v_maxWorkers_6497_, v___x_6521_);
v___x_6523_ = lean_uint64_dec_le(v_microChunks_6498_, v___x_6522_);
if (v___x_6523_ == 0)
{
uint8_t v___x_6524_;
v___x_6524_ = 0;
return v___x_6524_;
}
else
{
uint8_t v___x_6525_; uint8_t v___x_6526_;
v___x_6525_ = 2;
v___x_6526_ = lean_uint8_dec_le(v_topologyKind_6500_, v___x_6525_);
if (v___x_6526_ == 0)
{
uint8_t v___x_6527_;
v___x_6527_ = 0;
return v___x_6527_;
}
else
{
uint8_t v___x_6528_; uint8_t v___x_6529_;
v___x_6528_ = 1;
v___x_6529_ = lean_uint8_dec_eq(v_topologyKind_6500_, v___x_6528_);
if (v___x_6529_ == 0)
{
goto v___jp_6501_;
}
else
{
uint64_t v___x_6530_; uint8_t v___x_6531_;
v___x_6530_ = 6ULL;
v___x_6531_ = lean_uint64_dec_le(v_maxWorkers_6497_, v___x_6530_);
if (v___x_6531_ == 0)
{
uint8_t v___x_6532_;
v___x_6532_ = 0;
return v___x_6532_;
}
else
{
goto v___jp_6501_;
}
}
}
}
}
}
}
}
}
v___jp_6501_:
{
uint8_t v___x_6502_; uint8_t v___x_6503_;
v___x_6502_ = 2;
v___x_6503_ = lean_uint8_dec_eq(v_topologyKind_6500_, v___x_6502_);
if (v___x_6503_ == 0)
{
uint8_t v___x_6504_;
v___x_6504_ = 1;
return v___x_6504_;
}
else
{
uint64_t v___x_6505_; uint8_t v___x_6506_;
v___x_6505_ = 9ULL;
v___x_6506_ = lean_uint64_dec_le(v_maxWorkers_6497_, v___x_6505_);
if (v___x_6506_ == 0)
{
uint8_t v___x_6507_;
v___x_6507_ = 0;
return v___x_6507_;
}
else
{
uint8_t v___x_6508_;
v___x_6508_ = 1;
return v___x_6508_;
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_page_aligned_buffer(uint64_t v_addr_6749_, uint64_t v_allocBytes_6750_, uint64_t v_capacityBytes_6751_, uint64_t v_dirtyRssBytes_6752_, uint64_t v_maxBudgetBytes_6753_, uint64_t v_pageAlignMask_6754_){
_start:
{
uint64_t v___x_6767_; uint8_t v___x_6768_;
v___x_6767_ = 0ULL;
v___x_6768_ = lean_uint64_dec_lt(v___x_6767_, v_addr_6749_);
if (v___x_6768_ == 0)
{
uint8_t v___x_6769_;
v___x_6769_ = 0;
return v___x_6769_;
}
else
{
uint8_t v___x_6770_;
v___x_6770_ = lean_uint64_dec_lt(v___x_6767_, v_allocBytes_6750_);
if (v___x_6770_ == 0)
{
uint8_t v___x_6771_;
v___x_6771_ = 0;
return v___x_6771_;
}
else
{
uint8_t v___x_6772_;
v___x_6772_ = lean_uint64_dec_le(v_allocBytes_6750_, v_capacityBytes_6751_);
if (v___x_6772_ == 0)
{
uint8_t v___x_6773_;
v___x_6773_ = 0;
return v___x_6773_;
}
else
{
uint64_t v___x_6774_; uint8_t v___x_6775_;
v___x_6774_ = 4095ULL;
v___x_6775_ = lean_uint64_dec_eq(v_pageAlignMask_6754_, v___x_6774_);
if (v___x_6775_ == 0)
{
uint64_t v___x_6776_; uint8_t v___x_6777_;
v___x_6776_ = 16383ULL;
v___x_6777_ = lean_uint64_dec_eq(v_pageAlignMask_6754_, v___x_6776_);
if (v___x_6777_ == 0)
{
uint8_t v___x_6778_;
v___x_6778_ = 0;
return v___x_6778_;
}
else
{
goto v___jp_6755_;
}
}
else
{
goto v___jp_6755_;
}
}
}
}
v___jp_6755_:
{
uint64_t v___x_6756_; uint64_t v___x_6757_; uint64_t v___x_6758_; uint8_t v___x_6759_;
v___x_6756_ = lean_uint64_lor(v_addr_6749_, v_capacityBytes_6751_);
v___x_6757_ = lean_uint64_land(v___x_6756_, v_pageAlignMask_6754_);
v___x_6758_ = 0ULL;
v___x_6759_ = lean_uint64_dec_eq(v___x_6757_, v___x_6758_);
if (v___x_6759_ == 0)
{
uint8_t v___x_6760_;
v___x_6760_ = 0;
return v___x_6760_;
}
else
{
uint8_t v___x_6761_;
v___x_6761_ = lean_uint64_dec_le(v_dirtyRssBytes_6752_, v_maxBudgetBytes_6753_);
if (v___x_6761_ == 0)
{
uint8_t v___x_6762_;
v___x_6762_ = 0;
return v___x_6762_;
}
else
{
uint64_t v___x_6763_; uint8_t v___x_6764_;
v___x_6763_ = lean_uint64_sub(v_maxBudgetBytes_6753_, v_dirtyRssBytes_6752_);
v___x_6764_ = lean_uint64_dec_le(v_capacityBytes_6751_, v___x_6763_);
if (v___x_6764_ == 0)
{
uint8_t v___x_6765_;
v___x_6765_ = 0;
return v___x_6765_;
}
else
{
uint8_t v___x_6766_;
v___x_6766_ = 1;
return v___x_6766_;
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_select_isa(uint64_t v_detectedHwCaps_7021_, uint64_t v_requiredMask_7022_, uint8_t v_requestedVariantId_7023_, uint8_t v_maxVariantId_7024_){
_start:
{
uint8_t v___x_7025_; uint64_t v___y_7027_; uint8_t v___x_7031_;
v___x_7025_ = 0;
v___x_7031_ = lean_uint8_dec_lt(v___x_7025_, v_requestedVariantId_7023_);
if (v___x_7031_ == 0)
{
return v___x_7025_;
}
else
{
uint8_t v___x_7032_;
v___x_7032_ = lean_uint8_dec_le(v_requestedVariantId_7023_, v_maxVariantId_7024_);
if (v___x_7032_ == 0)
{
return v___x_7025_;
}
else
{
uint8_t v___x_7033_; uint8_t v___x_7034_;
v___x_7033_ = 6;
v___x_7034_ = lean_uint8_dec_le(v_maxVariantId_7024_, v___x_7033_);
if (v___x_7034_ == 0)
{
return v___x_7025_;
}
else
{
uint8_t v___x_7035_;
v___x_7035_ = lean_uint8_dec_eq(v_requestedVariantId_7023_, v___x_7025_);
if (v___x_7035_ == 0)
{
uint8_t v___x_7036_; uint8_t v___x_7037_;
v___x_7036_ = 1;
v___x_7037_ = lean_uint8_dec_eq(v_requestedVariantId_7023_, v___x_7036_);
if (v___x_7037_ == 0)
{
uint8_t v___x_7038_; uint8_t v___x_7039_;
v___x_7038_ = 2;
v___x_7039_ = lean_uint8_dec_eq(v_requestedVariantId_7023_, v___x_7038_);
if (v___x_7039_ == 0)
{
uint8_t v___x_7040_; uint8_t v___x_7041_;
v___x_7040_ = 3;
v___x_7041_ = lean_uint8_dec_eq(v_requestedVariantId_7023_, v___x_7040_);
if (v___x_7041_ == 0)
{
uint8_t v___x_7042_; uint8_t v___x_7043_;
v___x_7042_ = 4;
v___x_7043_ = lean_uint8_dec_eq(v_requestedVariantId_7023_, v___x_7042_);
if (v___x_7043_ == 0)
{
uint8_t v___x_7044_; uint8_t v___x_7045_;
v___x_7044_ = 5;
v___x_7045_ = lean_uint8_dec_eq(v_requestedVariantId_7023_, v___x_7044_);
if (v___x_7045_ == 0)
{
uint8_t v___x_7046_;
v___x_7046_ = lean_uint8_dec_eq(v_requestedVariantId_7023_, v___x_7033_);
if (v___x_7046_ == 0)
{
uint64_t v___x_7047_;
v___x_7047_ = 18446744073709551615ULL;
v___y_7027_ = v___x_7047_;
goto v___jp_7026_;
}
else
{
uint64_t v___x_7048_;
v___x_7048_ = 64512ULL;
v___y_7027_ = v___x_7048_;
goto v___jp_7026_;
}
}
else
{
uint64_t v___x_7049_;
v___x_7049_ = 31744ULL;
v___y_7027_ = v___x_7049_;
goto v___jp_7026_;
}
}
else
{
uint64_t v___x_7050_;
v___x_7050_ = 927ULL;
v___y_7027_ = v___x_7050_;
goto v___jp_7026_;
}
}
else
{
uint64_t v___x_7051_;
v___x_7051_ = 895ULL;
v___y_7027_ = v___x_7051_;
goto v___jp_7026_;
}
}
else
{
uint64_t v___x_7052_;
v___x_7052_ = 799ULL;
v___y_7027_ = v___x_7052_;
goto v___jp_7026_;
}
}
else
{
uint64_t v___x_7053_;
v___x_7053_ = 775ULL;
v___y_7027_ = v___x_7053_;
goto v___jp_7026_;
}
}
else
{
uint64_t v___x_7054_;
v___x_7054_ = 263ULL;
v___y_7027_ = v___x_7054_;
goto v___jp_7026_;
}
}
}
}
v___jp_7026_:
{
uint8_t v___x_7028_;
v___x_7028_ = lean_uint64_dec_eq(v_requiredMask_7022_, v___y_7027_);
if (v___x_7028_ == 0)
{
return v___x_7025_;
}
else
{
uint64_t v___x_7029_; uint8_t v___x_7030_;
v___x_7029_ = lean_uint64_land(v_detectedHwCaps_7021_, v_requiredMask_7022_);
v___x_7030_ = lean_uint64_dec_eq(v___x_7029_, v_requiredMask_7022_);
if (v___x_7030_ == 0)
{
return v___x_7025_;
}
else
{
return v_requestedVariantId_7023_;
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_isa_selection(uint64_t v_detectedHwCaps_7065_, uint64_t v_requiredMask_7066_, uint8_t v_selectedVariantId_7067_, uint8_t v_maxVariantId_7068_){
_start:
{
uint64_t v___y_7070_; uint8_t v___x_7079_;
v___x_7079_ = lean_uint8_dec_le(v_selectedVariantId_7067_, v_maxVariantId_7068_);
if (v___x_7079_ == 0)
{
uint8_t v___x_7080_;
v___x_7080_ = 0;
return v___x_7080_;
}
else
{
uint8_t v___x_7081_; uint8_t v___x_7082_;
v___x_7081_ = 6;
v___x_7082_ = lean_uint8_dec_le(v_maxVariantId_7068_, v___x_7081_);
if (v___x_7082_ == 0)
{
uint8_t v___x_7083_;
v___x_7083_ = 0;
return v___x_7083_;
}
else
{
uint8_t v___x_7084_; uint8_t v___x_7085_;
v___x_7084_ = 0;
v___x_7085_ = lean_uint8_dec_eq(v_selectedVariantId_7067_, v___x_7084_);
if (v___x_7085_ == 0)
{
uint8_t v___x_7086_; uint8_t v___x_7087_;
v___x_7086_ = 1;
v___x_7087_ = lean_uint8_dec_eq(v_selectedVariantId_7067_, v___x_7086_);
if (v___x_7087_ == 0)
{
uint8_t v___x_7088_; uint8_t v___x_7089_;
v___x_7088_ = 2;
v___x_7089_ = lean_uint8_dec_eq(v_selectedVariantId_7067_, v___x_7088_);
if (v___x_7089_ == 0)
{
uint8_t v___x_7090_; uint8_t v___x_7091_;
v___x_7090_ = 3;
v___x_7091_ = lean_uint8_dec_eq(v_selectedVariantId_7067_, v___x_7090_);
if (v___x_7091_ == 0)
{
uint8_t v___x_7092_; uint8_t v___x_7093_;
v___x_7092_ = 4;
v___x_7093_ = lean_uint8_dec_eq(v_selectedVariantId_7067_, v___x_7092_);
if (v___x_7093_ == 0)
{
uint8_t v___x_7094_; uint8_t v___x_7095_;
v___x_7094_ = 5;
v___x_7095_ = lean_uint8_dec_eq(v_selectedVariantId_7067_, v___x_7094_);
if (v___x_7095_ == 0)
{
uint8_t v___x_7096_;
v___x_7096_ = lean_uint8_dec_eq(v_selectedVariantId_7067_, v___x_7081_);
if (v___x_7096_ == 0)
{
uint64_t v___x_7097_;
v___x_7097_ = 18446744073709551615ULL;
v___y_7070_ = v___x_7097_;
goto v___jp_7069_;
}
else
{
uint64_t v___x_7098_;
v___x_7098_ = 64512ULL;
v___y_7070_ = v___x_7098_;
goto v___jp_7069_;
}
}
else
{
uint64_t v___x_7099_;
v___x_7099_ = 31744ULL;
v___y_7070_ = v___x_7099_;
goto v___jp_7069_;
}
}
else
{
uint64_t v___x_7100_;
v___x_7100_ = 927ULL;
v___y_7070_ = v___x_7100_;
goto v___jp_7069_;
}
}
else
{
uint64_t v___x_7101_;
v___x_7101_ = 895ULL;
v___y_7070_ = v___x_7101_;
goto v___jp_7069_;
}
}
else
{
uint64_t v___x_7102_;
v___x_7102_ = 799ULL;
v___y_7070_ = v___x_7102_;
goto v___jp_7069_;
}
}
else
{
uint64_t v___x_7103_;
v___x_7103_ = 775ULL;
v___y_7070_ = v___x_7103_;
goto v___jp_7069_;
}
}
else
{
uint64_t v___x_7104_;
v___x_7104_ = 263ULL;
v___y_7070_ = v___x_7104_;
goto v___jp_7069_;
}
}
}
v___jp_7069_:
{
uint8_t v___x_7071_;
v___x_7071_ = lean_uint64_dec_eq(v_requiredMask_7066_, v___y_7070_);
if (v___x_7071_ == 0)
{
uint8_t v___x_7072_;
v___x_7072_ = 0;
return v___x_7072_;
}
else
{
uint8_t v___x_7073_; uint8_t v___x_7074_;
v___x_7073_ = 0;
v___x_7074_ = lean_uint8_dec_eq(v_selectedVariantId_7067_, v___x_7073_);
if (v___x_7074_ == 0)
{
uint64_t v___x_7075_; uint8_t v___x_7076_;
v___x_7075_ = lean_uint64_land(v_detectedHwCaps_7065_, v_requiredMask_7066_);
v___x_7076_ = lean_uint64_dec_eq(v___x_7075_, v_requiredMask_7066_);
if (v___x_7076_ == 0)
{
return v___x_7073_;
}
else
{
uint8_t v___x_7077_;
v___x_7077_ = 1;
return v___x_7077_;
}
}
else
{
uint8_t v___x_7078_;
v___x_7078_ = 1;
return v___x_7078_;
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_fd_bounds(uint64_t v_rawWord_7387_, uint32_t v_fdOut_7388_){
_start:
{
uint64_t v___x_7389_; uint8_t v___x_7390_;
v___x_7389_ = 2147483647ULL;
v___x_7390_ = lean_uint64_dec_le(v_rawWord_7387_, v___x_7389_);
if (v___x_7390_ == 0)
{
uint8_t v___x_7391_;
v___x_7391_ = 0;
return v___x_7391_;
}
else
{
uint64_t v___x_7392_; uint8_t v___x_7393_;
v___x_7392_ = lean_uint32_to_uint64(v_fdOut_7388_);
v___x_7393_ = lean_uint64_dec_eq(v_rawWord_7387_, v___x_7392_);
if (v___x_7393_ == 0)
{
uint8_t v___x_7394_;
v___x_7394_ = 0;
return v___x_7394_;
}
else
{
uint8_t v___x_7395_;
v___x_7395_ = 1;
return v___x_7395_;
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_unix_path_bounds(uint64_t v_pathLen_7522_, uint8_t v_noInteriorNull_7523_){
_start:
{
uint64_t v___x_7524_; uint8_t v___x_7525_;
v___x_7524_ = 0ULL;
v___x_7525_ = lean_uint64_dec_lt(v___x_7524_, v_pathLen_7522_);
if (v___x_7525_ == 0)
{
uint8_t v___x_7526_;
v___x_7526_ = 0;
return v___x_7526_;
}
else
{
uint64_t v___x_7527_; uint8_t v___x_7528_;
v___x_7527_ = 103ULL;
v___x_7528_ = lean_uint64_dec_le(v_pathLen_7522_, v___x_7527_);
if (v___x_7528_ == 0)
{
uint8_t v___x_7529_;
v___x_7529_ = 0;
return v___x_7529_;
}
else
{
uint8_t v___x_7530_; uint8_t v___x_7531_;
v___x_7530_ = 1;
v___x_7531_ = lean_uint8_dec_eq(v_noInteriorNull_7523_, v___x_7530_);
if (v___x_7531_ == 0)
{
uint8_t v___x_7532_;
v___x_7532_ = 0;
return v___x_7532_;
}
else
{
return v___x_7530_;
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_cas_digest256(uint64_t v_e0_7663_, uint64_t v_e1_7664_, uint64_t v_e2_7665_, uint64_t v_e3_7666_, uint64_t v_c0_7667_, uint64_t v_c1_7668_, uint64_t v_c2_7669_, uint64_t v_c3_7670_, uint8_t v_hasPathSep_7671_){
_start:
{
uint64_t v___x_7672_; uint64_t v___x_7673_; uint64_t v___x_7674_; uint64_t v___x_7675_; uint8_t v___x_7676_;
v___x_7672_ = lean_uint64_lor(v_e0_7663_, v_e1_7664_);
v___x_7673_ = lean_uint64_lor(v___x_7672_, v_e2_7665_);
v___x_7674_ = lean_uint64_lor(v___x_7673_, v_e3_7666_);
v___x_7675_ = 0ULL;
v___x_7676_ = lean_uint64_dec_eq(v___x_7674_, v___x_7675_);
if (v___x_7676_ == 0)
{
uint64_t v___x_7677_; uint64_t v___x_7678_; uint64_t v___x_7679_; uint64_t v___x_7680_; uint64_t v___x_7681_; uint64_t v___x_7682_; uint64_t v___x_7683_; uint8_t v___x_7684_;
v___x_7677_ = lean_uint64_xor(v_e0_7663_, v_c0_7667_);
v___x_7678_ = lean_uint64_xor(v_e1_7664_, v_c1_7668_);
v___x_7679_ = lean_uint64_lor(v___x_7677_, v___x_7678_);
v___x_7680_ = lean_uint64_xor(v_e2_7665_, v_c2_7669_);
v___x_7681_ = lean_uint64_lor(v___x_7679_, v___x_7680_);
v___x_7682_ = lean_uint64_xor(v_e3_7666_, v_c3_7670_);
v___x_7683_ = lean_uint64_lor(v___x_7681_, v___x_7682_);
v___x_7684_ = lean_uint64_dec_eq(v___x_7683_, v___x_7675_);
if (v___x_7684_ == 0)
{
uint8_t v___x_7685_;
v___x_7685_ = 0;
return v___x_7685_;
}
else
{
uint8_t v___x_7686_; uint8_t v___x_7687_;
v___x_7686_ = 0;
v___x_7687_ = lean_uint8_dec_eq(v_hasPathSep_7671_, v___x_7686_);
if (v___x_7687_ == 0)
{
return v___x_7686_;
}
else
{
uint8_t v___x_7688_;
v___x_7688_ = 1;
return v___x_7688_;
}
}
}
else
{
uint8_t v___x_7689_;
v___x_7689_ = 0;
return v___x_7689_;
}
}
}

LEAN_EXPORT uint8_t leansys_verify_sigv4_envelope(uint64_t v_signedAtEpoch_7964_, uint64_t v_nowEpoch_7965_, uint64_t v_expiresSecs_7966_, uint32_t v_signedHeaderCount_7967_, uint8_t v_noHeaderCtl_7968_, uint8_t v_hostSigned_7969_){
_start:
{
uint8_t v___x_7970_; uint8_t v___x_7971_;
v___x_7970_ = 1;
v___x_7971_ = lean_uint8_dec_eq(v_noHeaderCtl_7968_, v___x_7970_);
if (v___x_7971_ == 0)
{
uint8_t v___x_7972_;
v___x_7972_ = 0;
return v___x_7972_;
}
else
{
uint8_t v___x_7973_;
v___x_7973_ = lean_uint8_dec_eq(v_hostSigned_7969_, v___x_7970_);
if (v___x_7973_ == 0)
{
uint8_t v___x_7974_;
v___x_7974_ = 0;
return v___x_7974_;
}
else
{
uint32_t v___x_7975_; uint8_t v___x_7976_;
v___x_7975_ = 0;
v___x_7976_ = lean_uint32_dec_lt(v___x_7975_, v_signedHeaderCount_7967_);
if (v___x_7976_ == 0)
{
uint8_t v___x_7977_;
v___x_7977_ = 0;
return v___x_7977_;
}
else
{
uint32_t v___x_7978_; uint8_t v___x_7979_;
v___x_7978_ = 32;
v___x_7979_ = lean_uint32_dec_le(v_signedHeaderCount_7967_, v___x_7978_);
if (v___x_7979_ == 0)
{
uint8_t v___x_7980_;
v___x_7980_ = 0;
return v___x_7980_;
}
else
{
uint64_t v___x_7981_; uint8_t v___x_7982_;
v___x_7981_ = 0ULL;
v___x_7982_ = lean_uint64_dec_lt(v___x_7981_, v_expiresSecs_7966_);
if (v___x_7982_ == 0)
{
uint8_t v___x_7983_;
v___x_7983_ = 0;
return v___x_7983_;
}
else
{
uint64_t v___x_7984_; uint8_t v___x_7985_;
v___x_7984_ = 604800ULL;
v___x_7985_ = lean_uint64_dec_le(v_expiresSecs_7966_, v___x_7984_);
if (v___x_7985_ == 0)
{
uint8_t v___x_7986_;
v___x_7986_ = 0;
return v___x_7986_;
}
else
{
uint64_t v___x_7987_; uint64_t v___x_7988_; uint8_t v___x_7989_;
v___x_7987_ = 18446744073709551615ULL;
v___x_7988_ = lean_uint64_sub(v___x_7987_, v_expiresSecs_7966_);
v___x_7989_ = lean_uint64_dec_le(v_signedAtEpoch_7964_, v___x_7988_);
if (v___x_7989_ == 0)
{
uint8_t v___x_7990_;
v___x_7990_ = 0;
return v___x_7990_;
}
else
{
uint64_t v___x_7991_; uint8_t v___x_7992_;
v___x_7991_ = lean_uint64_add(v_signedAtEpoch_7964_, v_expiresSecs_7966_);
v___x_7992_ = lean_uint64_dec_lt(v_nowEpoch_7965_, v___x_7991_);
if (v___x_7992_ == 0)
{
uint8_t v___x_7993_;
v___x_7993_ = 0;
return v___x_7993_;
}
else
{
return v___x_7970_;
}
}
}
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_cgroup_v2_budget(uint64_t v_memCurrentBytes_8239_, uint64_t v_memMaxBytes_8240_, uint64_t v_oomKillCount_8241_, uint8_t v_cgroupAttached_8242_){
_start:
{
uint8_t v___x_8243_; uint8_t v___x_8244_;
v___x_8243_ = 1;
v___x_8244_ = lean_uint8_dec_eq(v_cgroupAttached_8242_, v___x_8243_);
if (v___x_8244_ == 0)
{
uint8_t v___x_8245_;
v___x_8245_ = 0;
return v___x_8245_;
}
else
{
uint64_t v___x_8246_; uint8_t v___x_8247_;
v___x_8246_ = 0ULL;
v___x_8247_ = lean_uint64_dec_eq(v_oomKillCount_8241_, v___x_8246_);
if (v___x_8247_ == 0)
{
uint8_t v___x_8248_;
v___x_8248_ = 0;
return v___x_8248_;
}
else
{
uint8_t v___x_8249_;
v___x_8249_ = lean_uint64_dec_le(v_memCurrentBytes_8239_, v_memMaxBytes_8240_);
if (v___x_8249_ == 0)
{
uint8_t v___x_8250_;
v___x_8250_ = 0;
return v___x_8250_;
}
else
{
return v___x_8243_;
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_io_uring_ring(uint32_t v_sqHead_8408_, uint32_t v_sqTail_8409_, uint32_t v_ringEntries_8410_, uint32_t v_ringMask_8411_, uint32_t v_toSubmit_8412_){
_start:
{
uint32_t v___x_8413_; uint8_t v___x_8414_;
v___x_8413_ = 0;
v___x_8414_ = lean_uint32_dec_lt(v___x_8413_, v_ringEntries_8410_);
if (v___x_8414_ == 0)
{
uint8_t v___x_8415_;
v___x_8415_ = 0;
return v___x_8415_;
}
else
{
uint32_t v___x_8416_; uint8_t v___x_8417_;
v___x_8416_ = 4096;
v___x_8417_ = lean_uint32_dec_le(v_ringEntries_8410_, v___x_8416_);
if (v___x_8417_ == 0)
{
uint8_t v___x_8418_;
v___x_8418_ = 0;
return v___x_8418_;
}
else
{
uint32_t v___x_8419_; uint32_t v___x_8420_; uint32_t v___x_8421_; uint8_t v___x_8422_;
v___x_8419_ = 1;
v___x_8420_ = lean_uint32_sub(v_ringEntries_8410_, v___x_8419_);
v___x_8421_ = lean_uint32_land(v_ringEntries_8410_, v___x_8420_);
v___x_8422_ = lean_uint32_dec_eq(v___x_8421_, v___x_8413_);
if (v___x_8422_ == 0)
{
uint8_t v___x_8423_;
v___x_8423_ = 0;
return v___x_8423_;
}
else
{
uint8_t v___x_8424_;
v___x_8424_ = lean_uint32_dec_eq(v_ringMask_8411_, v___x_8420_);
if (v___x_8424_ == 0)
{
uint8_t v___x_8425_;
v___x_8425_ = 0;
return v___x_8425_;
}
else
{
uint32_t v___x_8426_; uint8_t v___x_8427_;
v___x_8426_ = lean_uint32_sub(v_sqTail_8409_, v_sqHead_8408_);
v___x_8427_ = lean_uint32_dec_le(v___x_8426_, v_ringEntries_8410_);
if (v___x_8427_ == 0)
{
uint8_t v___x_8428_;
v___x_8428_ = 0;
return v___x_8428_;
}
else
{
uint32_t v___x_8429_; uint8_t v___x_8430_;
v___x_8429_ = lean_uint32_sub(v_ringEntries_8410_, v___x_8426_);
v___x_8430_ = lean_uint32_dec_le(v_toSubmit_8412_, v___x_8429_);
if (v___x_8430_ == 0)
{
uint8_t v___x_8431_;
v___x_8431_ = 0;
return v___x_8431_;
}
else
{
uint8_t v___x_8432_;
v___x_8432_ = 1;
return v___x_8432_;
}
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_borrowed_view(uint64_t v_ptrAddr_8661_, uint64_t v_viewLen_8662_, uint64_t v_relOff_8663_, uint64_t v_subLen_8664_){
_start:
{
uint64_t v___x_8665_; uint8_t v___x_8666_;
v___x_8665_ = 0ULL;
v___x_8666_ = lean_uint64_dec_eq(v_ptrAddr_8661_, v___x_8665_);
if (v___x_8666_ == 0)
{
uint64_t v___x_8667_; uint64_t v___x_8668_; uint8_t v___x_8669_;
v___x_8667_ = 18446744073709551615ULL;
v___x_8668_ = lean_uint64_sub(v___x_8667_, v_viewLen_8662_);
v___x_8669_ = lean_uint64_dec_le(v_ptrAddr_8661_, v___x_8668_);
if (v___x_8669_ == 0)
{
uint8_t v___x_8670_;
v___x_8670_ = 0;
return v___x_8670_;
}
else
{
uint8_t v___x_8671_;
v___x_8671_ = lean_uint64_dec_le(v_relOff_8663_, v_viewLen_8662_);
if (v___x_8671_ == 0)
{
uint8_t v___x_8672_;
v___x_8672_ = 0;
return v___x_8672_;
}
else
{
uint64_t v___x_8673_; uint8_t v___x_8674_;
v___x_8673_ = lean_uint64_sub(v_viewLen_8662_, v_relOff_8663_);
v___x_8674_ = lean_uint64_dec_le(v_subLen_8664_, v___x_8673_);
if (v___x_8674_ == 0)
{
uint8_t v___x_8675_;
v___x_8675_ = 0;
return v___x_8675_;
}
else
{
uint8_t v___x_8676_;
v___x_8676_ = 1;
return v___x_8676_;
}
}
}
}
else
{
uint8_t v___x_8677_;
v___x_8677_ = 0;
return v___x_8677_;
}
}
}

LEAN_EXPORT uint8_t leansys_verify_step_reactor(uint64_t v_cmdEpoch_8870_, uint64_t v_minEpoch_8871_, uint64_t v_usedAfter_8872_, uint64_t v_quotaCap_8873_, uint32_t v_activeConns_8874_, uint32_t v_maxConns_8875_, uint8_t v_alreadySeen_8876_){
_start:
{
uint8_t v___x_8877_; uint8_t v___x_8878_;
v___x_8877_ = 0;
v___x_8878_ = lean_uint8_dec_eq(v_alreadySeen_8876_, v___x_8877_);
if (v___x_8878_ == 0)
{
return v___x_8877_;
}
else
{
uint8_t v___x_8879_;
v___x_8879_ = lean_uint64_dec_le(v_minEpoch_8871_, v_cmdEpoch_8870_);
if (v___x_8879_ == 0)
{
return v___x_8877_;
}
else
{
uint8_t v___x_8880_;
v___x_8880_ = lean_uint64_dec_le(v_usedAfter_8872_, v_quotaCap_8873_);
if (v___x_8880_ == 0)
{
return v___x_8877_;
}
else
{
uint8_t v___x_8881_;
v___x_8881_ = lean_uint32_dec_le(v_activeConns_8874_, v_maxConns_8875_);
if (v___x_8881_ == 0)
{
return v___x_8877_;
}
else
{
uint32_t v___x_8882_; uint8_t v___x_8883_;
v___x_8882_ = 1024;
v___x_8883_ = lean_uint32_dec_le(v_maxConns_8875_, v___x_8882_);
if (v___x_8883_ == 0)
{
return v___x_8877_;
}
else
{
uint8_t v___x_8884_;
v___x_8884_ = 1;
return v___x_8884_;
}
}
}
}
}
}
}

LEAN_EXPORT uint8_t leansys_verify_stream_relay(uint8_t v_clientGone_9102_, uint8_t v_upstreamDead_9103_, uint8_t v_firstChunkSeen_9104_, uint8_t v_atFrameBoundary_9105_, uint64_t v_prefillElapsedMs_9106_, uint64_t v_prefillMaxMs_9107_, uint64_t v_idleMs_9108_, uint64_t v_idleMaxMs_9109_, uint64_t v_keepaliveDueMs_9110_, uint64_t v_pendingTxBytes_9111_, uint64_t v_maxBufferBytes_9112_){
_start:
{
uint8_t v___x_9124_; uint8_t v___x_9128_;
v___x_9124_ = 0;
v___x_9128_ = lean_uint8_dec_eq(v_clientGone_9102_, v___x_9124_);
if (v___x_9128_ == 0)
{
return v___x_9124_;
}
else
{
uint8_t v___x_9129_;
v___x_9129_ = lean_uint8_dec_eq(v_upstreamDead_9103_, v___x_9124_);
if (v___x_9129_ == 0)
{
return v___x_9124_;
}
else
{
uint64_t v___x_9130_; uint8_t v___x_9131_;
v___x_9130_ = 0ULL;
v___x_9131_ = lean_uint64_dec_lt(v___x_9130_, v_maxBufferBytes_9112_);
if (v___x_9131_ == 0)
{
return v___x_9124_;
}
else
{
uint8_t v___x_9132_;
v___x_9132_ = lean_uint64_dec_le(v_pendingTxBytes_9111_, v_maxBufferBytes_9112_);
if (v___x_9132_ == 0)
{
return v___x_9124_;
}
else
{
uint8_t v___x_9133_;
v___x_9133_ = lean_uint8_dec_eq(v_firstChunkSeen_9104_, v___x_9124_);
if (v___x_9133_ == 0)
{
goto v___jp_9125_;
}
else
{
uint8_t v___x_9134_;
v___x_9134_ = lean_uint64_dec_le(v_prefillElapsedMs_9106_, v_prefillMaxMs_9107_);
if (v___x_9134_ == 0)
{
return v___x_9124_;
}
else
{
goto v___jp_9125_;
}
}
}
}
}
}
v___jp_9113_:
{
uint8_t v___x_9114_; uint8_t v___x_9115_;
v___x_9114_ = 1;
v___x_9115_ = lean_uint8_dec_eq(v_atFrameBoundary_9105_, v___x_9114_);
if (v___x_9115_ == 0)
{
uint8_t v___x_9116_;
v___x_9116_ = 2;
return v___x_9116_;
}
else
{
uint64_t v___x_9117_; uint8_t v___x_9118_;
v___x_9117_ = 0ULL;
v___x_9118_ = lean_uint64_dec_lt(v___x_9117_, v_keepaliveDueMs_9110_);
if (v___x_9118_ == 0)
{
uint8_t v___x_9119_;
v___x_9119_ = 2;
return v___x_9119_;
}
else
{
uint8_t v___x_9120_;
v___x_9120_ = lean_uint64_dec_le(v_keepaliveDueMs_9110_, v_idleMs_9108_);
if (v___x_9120_ == 0)
{
uint8_t v___x_9121_;
v___x_9121_ = 2;
return v___x_9121_;
}
else
{
uint8_t v___x_9122_;
v___x_9122_ = lean_uint64_dec_eq(v_pendingTxBytes_9111_, v___x_9117_);
if (v___x_9122_ == 0)
{
uint8_t v___x_9123_;
v___x_9123_ = 2;
return v___x_9123_;
}
else
{
return v___x_9114_;
}
}
}
}
}
v___jp_9125_:
{
uint8_t v___x_9126_;
v___x_9126_ = lean_uint8_dec_eq(v_firstChunkSeen_9104_, v___x_9124_);
if (v___x_9126_ == 0)
{
uint8_t v___x_9127_;
v___x_9127_ = lean_uint64_dec_le(v_idleMs_9108_, v_idleMaxMs_9109_);
if (v___x_9127_ == 0)
{
return v___x_9124_;
}
else
{
goto v___jp_9113_;
}
}
else
{
goto v___jp_9113_;
}
}
}
}
