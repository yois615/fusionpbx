require "resources.functions.config"

local Bookmarks = require "resources.functions.streamfile_bookmarks"
local log = require "resources.functions.log".streamfile
local bookmarks = Bookmarks.new(session:getVariable("domain_uuid"), session:getVariable("caller_id_number"))
if not bookmarks then return end

local sounds_dir = session:getVariable("sounds_dir")
local language = session:getVariable("default_language") or "en"
local dialect = session:getVariable("default_dialect") or "us"
local voice = session:getVariable("default_voice") or "callie"
local prompt_dir = sounds_dir .. "/" .. language .. "/" .. dialect .. "/" .. voice .."/"

session:answer()
while session:ready() do
	local number = session:playAndGetDigits(1, 1, 3, 5000, "#", prompt_dir .. "ivr/ivr-choose_bookmark.wav", "", "^[0-9*]$")
	if not session:ready() or not number or number == "" or number == "*" then break end

	local bookmark, err = bookmarks:get(tonumber(number))
	if err then break end
	if not bookmark then
		session:streamFile(prompt_dir .. "ivr/ivr-bookmark_missing.wav")
	else
		local offset = tonumber(bookmark.bookmark_offset)
		if not bookmark.file_name or bookmark.file_name == "" or not offset or offset < 0 or offset > 2147483647 then
			log.err("Invalid streamfile bookmark for slot " .. number)
			break
		end
		session:setVariable("streamfile_bookmark_offset", tostring(offset))
		session:executeString("lua streamfile.lua " .. bookmark.file_name)
		session:setVariable("streamfile_bookmark_offset", nil)
		break
	end
end
