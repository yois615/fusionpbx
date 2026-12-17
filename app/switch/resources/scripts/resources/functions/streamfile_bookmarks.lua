local Database = require "resources.functions.database"
local log = require "resources.functions.log".streamfile

local Bookmarks = {}
Bookmarks.__index = Bookmarks

function Bookmarks.new(domain_uuid, caller_id_number)
	if not domain_uuid or domain_uuid == "" or not caller_id_number or caller_id_number == "" then
		log.err("Cannot use streamfile bookmarks without a domain and caller ID number")
		return nil
	end
	return setmetatable({domain_uuid = domain_uuid, caller_id_number = caller_id_number}, Bookmarks)
end

function Bookmarks:key(number)
	return self.domain_uuid .. ":" .. #self.caller_id_number .. ":" .. self.caller_id_number .. ":" .. number
end

function Bookmarks:delete(number)
	local dbh = Database.new("system")
	local sql = [[
		DELETE FROM v_streamfile_bookmarks
		WHERE bookmark_key = :key AND domain_uuid = :domain_uuid AND caller_id_number = :caller_id_number
	]]
	local ok, err = dbh:query(sql, {
		key = self:key(number), domain_uuid = self.domain_uuid, caller_id_number = self.caller_id_number
	})
	dbh:release()
	if not ok then
		log.err("Failed to delete streamfile bookmark: " .. tostring(err))
	end
	return ok
end

function Bookmarks:save(number, file_name, offset)
	local dbh = Database.new("system")
	local sql = [[
		INSERT INTO v_streamfile_bookmarks
			(bookmark_key, domain_uuid, caller_id_number, bookmark_number, file_name, bookmark_offset, saved_epoch)
		VALUES (:key, :domain_uuid, :caller_id_number, :number, :file_name, :offset, :saved_epoch)
		ON CONFLICT (bookmark_key) DO UPDATE SET
			file_name = EXCLUDED.file_name, bookmark_offset = EXCLUDED.bookmark_offset, saved_epoch = EXCLUDED.saved_epoch
	]]
	local ok, err = dbh:query(sql, {
		key = self:key(number), domain_uuid = self.domain_uuid, caller_id_number = self.caller_id_number,
		number = number, file_name = file_name, offset = offset, saved_epoch = os.time()
	})
	dbh:release()
	if not ok then
		log.err("Failed to save streamfile bookmark: " .. tostring(err))
	end
	return ok
end

function Bookmarks:get(number)
	local dbh = Database.new("system")
	local row
	local ok, err = dbh:query([[
		SELECT file_name, bookmark_offset FROM v_streamfile_bookmarks
		WHERE bookmark_key = :key AND domain_uuid = :domain_uuid AND caller_id_number = :caller_id_number
	]], {key = self:key(number), domain_uuid = self.domain_uuid, caller_id_number = self.caller_id_number}, function(result)
		row = result
	end)
	dbh:release()
	if not ok then
		err = err or "database query failed"
		log.err("Failed to retrieve streamfile bookmark: " .. tostring(err))
	end
	return row, err
end

return Bookmarks
