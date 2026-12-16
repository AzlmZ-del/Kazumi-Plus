
¶
omofun-app.proto
content.v1"ˆ

VodSummary
vod_id (RvodId
title (	Rtitle
	cover_url (	RcoverUrl
remarks (	Rremarks
genres (	Rgenres
year (	Ryear
region (	Rregion
language (	Rlanguage 
description	 (	Rdescription
score (Rscore"b
SearchVodsRequest
keyword (	Rkeyword
	page_size (RpageSize
cursor (	Rcursor"’
SearchVodsResponse
total (Rtotal*
vods (2.content.v1.VodSummaryRvods
next_cursor (	R
nextCursor
has_more (RhasMore"{
ListVodsRequest
category_id (R
categoryId
sort (	Rsort
	page_size (RpageSize
cursor (	Rcursor"z
ListVodsResponse*
vods (2.content.v1.VodSummaryRvods
next_cursor (	R
nextCursor
has_more (RhasMore"P
ListRecommendedVodsRequest
vod_id (RvodId
	page_size (RpageSize"I
ListRecommendedVodsResponse*
vods (2.content.v1.VodSummaryRvods"[
ListCategoryHighlightsRequest!
filter_bytes (RfilterBytes
field_2 (Rfield2",
GetVodDetailRequest
vod_id (RvodId"?
GetVodDetailResponse'
vod (2.content.v1.VodDetailRvod"Ú
	VodDetail
vod_id (RvodId
title (	Rtitle
alias (	Ralias
	cover_url (	RcoverUrl
genres (	Rgenres
actors (	Ractors
	directors (	R	directors
staff (	Rstaff 
description
 (	Rdescription
region (	Rregion
language (	Rlanguage
year (	Ryear1
routes (2.content.v1.PlaybackRouteRroutes#
comment_count (RcommentCount
status (	Rstatus
score (Rscore
field_21 (Rfield21"S
PlaybackRoute
name (	Rname.
group (2.content.v1.EpisodeGroupRgroup"Š
EpisodeGroup
group_id (RgroupId
version (	Rversion/
episodes (2.content.v1.EpisodeRepisodes
badge (	Rbadge"O
Episode
name (	Rname
resource (	Rresource
index (Rindex"÷
ParseResourceV2Request
resource (	Rresource1
client (2.content.v1.ClientContextRclient

request_id (	R	requestId
vod_id (RvodId

route_name (	R	routeName#
episode_index (RepisodeIndex
extra
 (	Rextra"Ž
ClientContext
platform (	Rplatform%
client_version (	RclientVersion!
version_code (RversionCode
field_4 (Rfield4"Ü
ParseResourceV2Response
code (Rcode
message (	Rmessage
	timestamp (R	timestamp
field_4 (Rfield4(
play (2.content.v1.PlayInfoRplay
field_6 (Rfield6
field_11 (Rfield11"g
PlayInfo
url (	Rurl0
headers (2.content.v1.HttpHeaderRheaders
field_3 (Rfield3"6

HttpHeader
name (	Rname
value (	Rvalue2Œ
ContentServiceK

SearchVods.content.v1.SearchVodsRequest.content.v1.SearchVodsResponseQ
GetVodDetail.content.v1.GetVodDetailRequest .content.v1.GetVodDetailResponseZ
ParseResourceV2".content.v1.ParseResourceV2Request#.content.v1.ParseResourceV2Responsebproto3
Ô
omofun-login.protouser.v1"e
LoginRequest

identifier (	R
identifier
password (	Rpassword
login_ip (	RloginIp"À

AuthTokens!
access_token (	RaccessToken#
refresh_token (	RrefreshToken

expires_in (R	expiresIn,
refresh_expires_in (RrefreshExpiresIn

token_type (	R	tokenType"<
LoginResponse+
tokens (2.user.v1.AuthTokensRtokens2E
UserService6
Login.user.v1.LoginRequest.user.v1.LoginResponsebproto3