-- Placeholder for survey
-- circle_survey/index.lua
--
-- This file belongs to a standalone project
-- by the Circle to survey callers about magazine
-- articles and vote.
--
-- (c) 2023 The Voice of Lakewood, Circle Magazine
-- and Joseph Nadiv <ynadiv@corpit.xyz>
require "resources.functions.config";
require "resources.functions.split";
require "resources.functions.mkdir";
debug.sql = true;
json = freeswitch.JSON();

-- connect to the database
local Database = require "resources.functions.database";
dbh = Database.new('system');

-- Get which survey we're doing and session variables
circle_survey_uuid = argv[1];
domain_name = session:getVariable("domain_name");
domain_uuid = session:getVariable("domain_uuid");
caller_id_name = session:getVariable("caller_id_name");
caller_id_number = session:getVariable("caller_id_number");
uuid = session:getVariable("uuid");

-- set the defaults
max_tries = 3;
digit_timeout = 5000;
max_len_seconds = 15;

--define uuid function
    local random = math.random;
    function gen_uuid()
        local template ='xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx';
        return string.gsub(template, '[xy]', function (c)
            local v = (c == 'x') and random(0, 0xf) or random(8, 0xb);
            return string.format('%x', v);
        end)
    end

-- Function to save vote
function save_vote(vote, voicemail_message_uuid, reason, sequence_id)
    -- save the vote
    local sql = "INSERT INTO v_circle_survey_votes (circle_survey_customer_uuid, vote, voicemail_message_uuid, call_uuid, circle_survey_uuid, sequence_id, domain_uuid";
    if reason ~= nil then
        sql = sql .. ", reason";
    end
    sql = sql .. ")";
    sql = sql .. " values (:circle_survey_customer_uuid, :vote, :voicemail_message_uuid, :uuid, :circle_survey_uuid, :sequence_id, :domain_uuid";
    if reason ~= nil then
        sql = sql .. ", :reason";
    end
    sql = sql .. ")";
    local params = {
        circle_survey_customer_uuid = circle_survey_customer_uuid,
        vote = vote or 0,
        voicemail_message_uuid = voicemail_message_uuid or 'NULL',
        uuid = uuid,
        circle_survey_uuid = circle_survey_uuid,
        sequence_id = sequence_id,
        domain_uuid = domain_uuid,
        reason = reason
    }
    dbh:query(sql, params);
end

-- set the recordings directory
local recordings_dir = recordings_dir .. "/" .. domain_name .. "/";

survey_questions = {};

-- Strip E.164 plus sign
if (string.sub(caller_id_number, 1, 1) == "+") then
    caller_id_number = string.sub(caller_id_number, 2);
end

session:answer();
session:execute("playback", "silence_stream://300");

-- Reject bad callerID
if (string.len(caller_id_number) < 10 or tonumber(caller_id_number) == nil) then
    -- TODO play rejection
    -- session:streamFile(audio_dir .. "bad_caller_id.wav");
    session:hangup();
end

-- Get survey config
if session:ready() then
    local sql = [[SELECT * FROM v_circle_surveys
					WHERE domain_uuid = :domain_uuid
					AND circle_survey_uuid = :circle_survey_uuid]];
    local params = {
        domain_uuid = domain_uuid,
        circle_survey_uuid = circle_survey_uuid
    };
    if (debug["sql"]) then
        freeswitch.consoleLog("notice", "[circle_survey] SQL: " .. sql .. "; params:" .. json:encode(params) .. "\n");
    end
    dbh:query(sql, params, function(row)
        greeting_file = row["greeting"];
        exit_file = row["exit_file"];
        age_file = row['age_file'];
        zip_code_file = row['zip_code_file'];
        greeting_suffix = row['greeting_suffix'];
        gender_file = row['gender_file'];
        question_answered_file = row['question_answered_file'];
        exit_action = row["exit_action"];
        reason_file = row["reason_file"];
        reason_0_file = row["reason_0_file"];
        ask_reason_below = row["ask_reason_below"];
        ask_only_odd_even = row["ask_only_odd_even"];
    end);

    if ask_only_odd_even ~= nil and ask_only_odd_even == "true" then
        local seconds = os.time() 
        even_second = seconds % 2 == 0
    end

    -- Play greeting
    session:streamFile(recordings_dir .. greeting_file);
end

-- Preload conditional exits (ordered list) and the questions they apply to
conditional_exits = {};
conditional_questions = {};
conditional_exit_answer = {};
if session:ready() then
    local sql = [[SELECT question_sequence_id, answer, exit_action
        FROM v_circle_survey_conditional_exits
        WHERE domain_uuid = :domain_uuid
        AND circle_survey_uuid = :circle_survey_uuid
        ORDER BY conditional_order ASC, question_sequence_id ASC]];
    local params = {
        domain_uuid = domain_uuid,
        circle_survey_uuid = circle_survey_uuid
    };
    if (debug["sql"]) then
        freeswitch.consoleLog("notice",
            "[circle_survey_conditional_exits] SQL: " .. sql .. "; params:" .. json:encode(params) .. "\n");
    end
    dbh:query(sql, params, function(row)
        local question_id = tonumber(row["question_sequence_id"]);
        local answer = tonumber(row["answer"]);
        if question_id ~= nil and answer ~= nil and row["exit_action"] ~= nil and string.len(row["exit_action"]) > 0 then
            table.insert(conditional_exits, {
                question_sequence_id = question_id,
                answer = answer,
                exit_action = row["exit_action"]
            });
            conditional_questions[question_id] = true;
        end
    end);
end

-- Caller answers keyed by question sequence_id
survey_answers = {};

        if session:ready() and greeting_suffix ~= nil and string.len(greeting_suffix) > 0 then
            session:streamFile(recordings_dir .. greeting_suffix)
        end

-- Demographic data
        if session:ready() and age_file ~= nil and string.len(age_file) > 0 then
            session:flushDigits();
            local exit = false;
            local tries = 0;
            while (session:ready() and exit == false) do
                age = session:playAndGetDigits(1, 2, 3, digit_timeout, "#", recordings_dir .. age_file, "", "\\d+");
                if tonumber(age) ~= nil and tonumber(age) > 3 then
                    exit = true;
                else
                    tries = tries + 1;
                    if tries == max_tries then session:hangup(); end;
                end
            end
        end

        if session:ready() and gender_file ~= nil and string.len(gender_file) > 0 then
            session:flushDigits();
            local exit = false;
            local tries = 0;
            while (session:ready() and exit == false) do
                local gender_num = session:playAndGetDigits(1, 1, 3, digit_timeout, "#", recordings_dir .. gender_file,
                    "", "[12]");
                if tonumber(gender_num) ~= nil and tonumber(gender_num) > 0 and tonumber(gender_num) < 3 then
                    exit = true;
                    if tonumber(gender_num) == 1 then
                        gender = "male";
                    else
                        gender = "female";
                    end
                else
                    tries = tries + 1;
                    if tries == max_tries then session:hangup(); end;
                end
            end
        end

        if session:ready() and zip_code_file ~= nil and string.len(zip_code_file) > 0 then
            session:flushDigits();
            local exit = false;
            local tries = 0;
            while (session:ready() and exit == false) do
                zip_code = session:playAndGetDigits(5, 5, 3, digit_timeout, "#", recordings_dir .. zip_code_file,
                    "", "\\d+");
                if tonumber(zip_code) ~= nil and tonumber(zip_code) > 0 then
                    exit = true;
                else
                    tries = tries + 1;
                    if tries == max_tries then session:hangup(); end;
                end
            end
        end

-- Resolve the customer after collecting demographics.
-- If either age or gender is not collected, match on caller ID only.
local voted_already = nil;
if session:ready() then
    local sql = [[SELECT c.circle_survey_customer_uuid,
            CASE WHEN EXISTS (
                SELECT 1 FROM v_circle_survey_votes v
                WHERE v.domain_uuid = c.domain_uuid
                AND v.circle_survey_uuid = :circle_survey_uuid
                AND v.circle_survey_customer_uuid = c.circle_survey_customer_uuid
            ) THEN 1 ELSE 0 END AS voted_already
            FROM v_circle_survey_customer c
            WHERE c.domain_uuid = :domain_uuid
            AND c.caller_id_number = :caller_id_number]];
    local params = {
        domain_uuid = domain_uuid,
        caller_id_number = caller_id_number,
        circle_survey_uuid = circle_survey_uuid
    };
    if age ~= nil and gender ~= nil then
        sql = sql .. " AND c.age = :age AND c.gender = :gender";
        params.age = age;
        params.gender = gender;
    end
    -- Prefer a customer who has already voted in this survey. Otherwise,
    -- consistently select the first matching UUID.
    sql = sql .. " ORDER BY voted_already DESC, c.circle_survey_customer_uuid ASC LIMIT 1";
    if (debug["sql"]) then
        freeswitch.consoleLog("notice", "[circle_survey_customer] SQL: " .. sql .. "; params:" .. json:encode(params) .. "\n");
    end
    dbh:query(sql, params, function(row)
        circle_survey_customer_uuid = row["circle_survey_customer_uuid"];
        voted_already = row["voted_already"];
    end);
end

if session:ready() and circle_survey_customer_uuid ~= nil then
    -- Only a vote in this survey blocks participation, not an existing customer.
    if tonumber(voted_already) ~= nil and tonumber(voted_already) > 0 then
        -- You voted already
        local f = io.open(recordings_dir .. "already-voted.wav", "r");
        if f ~= nil then
            io.close(f)
            session:streamFile(recordings_dir .. "already-voted.wav");
        end
        session:hangup();
    end
end

-- Create the customer once, before collecting votes, or update the ZIP code
-- for an eligible existing customer. Do not change their identity fields.
if session:ready() then
    if (circle_survey_customer_uuid == nil) then
        circle_survey_customer_uuid = gen_uuid();
        local sql = "INSERT INTO v_circle_survey_customer (circle_survey_customer_uuid, caller_id_number, ";
        sql = sql .. " caller_id_name, domain_uuid, gender, age, zip_code)";
        sql = sql .. " values (:circle_survey_customer_uuid, :caller_id_number, :caller_id_name, :domain_uuid, ";
        sql = sql .. (gender ~= nil and ":gender" or "NULL") .. ", ";
        sql = sql .. (age ~= nil and ":age" or "NULL") .. ", ";
        sql = sql .. (zip_code ~= nil and ":zip_code" or "NULL") .. ");";
        local params = {
            caller_id_name = caller_id_name,
            caller_id_number = caller_id_number,
            domain_uuid = domain_uuid,
            circle_survey_customer_uuid = circle_survey_customer_uuid,
            gender = gender,
            age = age,
            zip_code = zip_code
        }
        if (debug["sql"]) then
            freeswitch.consoleLog("notice", "[circle_survey_customer] SQL: " .. sql .. "; params:" .. json:encode(params) .. "\n");
        end
        dbh:query(sql, params);
    elseif zip_code ~= nil then
        local sql = [[UPDATE v_circle_survey_customer
                SET zip_code = :zip_code
                WHERE domain_uuid = :domain_uuid
                AND circle_survey_customer_uuid = :circle_survey_customer_uuid]];
        local params = {
            domain_uuid = domain_uuid,
            circle_survey_customer_uuid = circle_survey_customer_uuid,
            zip_code = zip_code
        };
        if (debug["sql"]) then
            freeswitch.consoleLog("notice", "[circle_survey_customer] SQL: " .. sql .. "; params:" .. json:encode(params) .. "\n");
        end
        dbh:query(sql, params);
    end
end

-- loop through questions
if session:ready() then
    local sql = [[SELECT * FROM v_circle_survey_questions
        WHERE domain_uuid = :domain_uuid
        AND circle_survey_uuid = :circle_survey_uuid
	ORDER BY sequence_id]];
    local params = {
        domain_uuid = domain_uuid,
        circle_survey_uuid = circle_survey_uuid
    };
    if (debug["sql"]) then
        freeswitch.consoleLog("notice",
            "[circle_survey_questions] SQL: " .. sql .. "; params:" .. json:encode(params) .. "\n");
    end
    dbh:query(sql, params, function(row)
        local question = {};
        question['recording'] = row['recording'];
        question['highest_number'] = row['highest_number'];
        question['recording_suffix'] = row['recording_suffix'];
        question['voicemail_box'] = row['voicemail_box'];
        question['question_type'] = row['question_type'];
        table.insert(survey_questions, row['sequence_id'], question);
    end);
end

if session:ready() then
    for i, question in ipairs(survey_questions) do    
        if ask_only_odd_even == "true" and even_second and i % 2 ~= 0 then
            -- Question is odd but we ask only even
        elseif ask_only_odd_even == "true" and not even_second and i % 2 == 0 then
            -- Question is even but we ask only odd
        elseif question['question_type'] == 'numeric' or question['question_type'] == '' then
            session:flushDigits();
            local exit = false;
            local reason = nil;
            local tries = 0;
            while (session:ready() and exit == false) do
                if question['recording_suffix'] ~= nil and string.len(question['recording_suffix']) > 0 then
                    session:streamFile(recordings_dir .. question['recording']);
                    dtmf_digits = session:playAndGetDigits(1, 1, 3, digit_timeout, "#", recordings_dir .. question["recording_suffix"],
                    "", "");
                else
                    dtmf_digits = session:playAndGetDigits(1, 1, 3, digit_timeout, "#", recordings_dir .. question["recording"],
                    "", "");
                end
                if tonumber(dtmf_digits) == nil or tonumber(dtmf_digits) <= tonumber(question['highest_number']) then
                    exit = true;
                else
                    tries = tries + 1;
                    if tries == max_tries then session:hangup(); end;
                end
            end

            if tonumber(dtmf_digits) ~= nil then
                -- If they voted 0 then ask for a reason
                if tonumber(dtmf_digits) == 0 and reason_0_file ~= nil and string.len(reason_0_file) > 0 then
                    session:flushDigits();
                    local exit = false;
                    local tries = 0;
                    while (session:ready() and exit == false) do
                        reason = session:playAndGetDigits(1, 1, 3, digit_timeout, "#", recordings_dir .. reason_0_file,
                            "", "");
                        if tonumber(reason) ~= nil and tonumber(reason) > 0 then
                            exit = true;
                        else
                            tries = tries + 1;
                            if tries == max_tries then session:hangup(); end;
                        end
                    end
                elseif tonumber(ask_reason_below) ~= nil and tonumber(dtmf_digits) <= tonumber(ask_reason_below) and reason_file ~= nil and string.len(reason_file) ~= 0 then
                    session:flushDigits();
                    local exit = false;
                    local tries = 0;
                    while (session:ready() and exit == false) do
                        reason = session:playAndGetDigits(1, 1, 3, digit_timeout, "#", recordings_dir .. reason_file,
                            "", "");
                        if tonumber(reason) ~= nil and tonumber(reason) > 0 then
                            exit = true;
                        else
                            tries = tries + 1;
                            if tries == max_tries then session:hangup(); end;
                        end
                    end
                end
                if question_answered_file ~= nil and string.len(question_answered_file) > 0 then
                    session:streamFile(recordings_dir .. question_answered_file);
                end
                save_vote(dtmf_digits, nil, reason, i)
                if conditional_questions[i] then
                    conditional_exit_answer[i] = tonumber(dtmf_digits);
                end
            end
        elseif question['question_type'] == 'voicemail' and string.len(question['voicemail_box']) > 0 then
            local sql = [[SELECT * FROM v_voicemails
                        WHERE domain_uuid = :domain_uuid
                        AND voicemail_uuid = :voicemail_uuid
                        AND voicemail_enabled = 'true' ]];
            local params = {
                domain_uuid = domain_uuid,
                voicemail_uuid = question['voicemail_box']
            };
            local vm = dbh:first_row(sql, params);
            if vm.voicemail_id == nil then
                -- Skip question
                freeswitch.consoleLog("notice", "Voicemail ID not found, skipping question " .. i .. "\n");
            else
                voicemail_message_uuid = gen_uuid();
                if question['recording_suffix'] ~= nil and string.len(question['recording_suffix']) > 0 then
                    session:streamFile(recordings_dir .. question['recording'] .. '!' .. recordings_dir .. question['recording_suffix']);
                else
                    session:streamFile(recordings_dir .. question['recording']);
                end
                session:execute("playback", "silence_stream://200");
                session:streamFile("tone_stream://L=1;%(500, 0, 640)");
                start_epoch = os.time();
                --make sure the voicemail_dir exists
                voicemail_dir = "/var/lib/freeswitch/storage/voicemail/default/" .. domain_name;
                mkdir(voicemail_dir .. "/" .. vm.voicemail_id);
                result = session:recordFile(voicemail_dir .. "/" .. vm.voicemail_id .. "/msg_" .. voicemail_message_uuid .. ".wav", question['highest_number'],
                    500, 4);
                message_length = (os.time() - start_epoch);
                session:unsetInputCallback();

                caller_id_name = string.gsub(caller_id_name, "'", "''");
                local sql = {}
                table.insert(sql, "INSERT INTO v_voicemail_messages ");
                table.insert(sql, "(");
                table.insert(sql, "voicemail_message_uuid, ");
                table.insert(sql, "domain_uuid, ");
                table.insert(sql, "voicemail_uuid, ");
                table.insert(sql, "created_epoch, ");
                table.insert(sql, "caller_id_name, ");
                table.insert(sql, "caller_id_number, ");
                table.insert(sql, "message_length ");
                table.insert(sql, ") ");
                table.insert(sql, "VALUES ");
                table.insert(sql, "( ");
                table.insert(sql, ":voicemail_message_uuid, ");
                table.insert(sql, ":domain_uuid, ");
                table.insert(sql, ":voicemail_uuid, ");
                table.insert(sql, ":start_epoch, ");
                table.insert(sql, ":caller_id_name, ");
                table.insert(sql, ":caller_id_number, ");
                table.insert(sql, ":message_length ");
                table.insert(sql, ") ");
                sql = table.concat(sql, "\n");
                local params = {
                    voicemail_message_uuid = voicemail_message_uuid,
                    domain_uuid = domain_uuid,
                    voicemail_uuid = question['voicemail_box'],
                    start_epoch = start_epoch,
                    caller_id_name = caller_id_name,
                    caller_id_number = caller_id_number,
                    voicemail_id = vm.voicemail_id,
                    message_length = message_length
                };
                if (debug["sql"]) then
                    freeswitch.consoleLog("notice", "[voicemail] SQL: " .. sql .. "; params:" .. json:encode(params) .. "\n");
                end
                dbh:query(sql, params);
                save_vote(nil, voicemail_message_uuid, reason, i)
            end
        end
    end
end

-- Evaluate conditional exits (first match by conditional_order wins)
local final_exit_action = exit_action;
for _, condition in ipairs(conditional_exits) do
    if conditional_exit_answer[condition.question_sequence_id] == condition.answer then
        final_exit_action = condition.exit_action;
        freeswitch.consoleLog("notice", "[circle_survey] conditional exit matched: question "
            .. condition.question_sequence_id .. " = " .. condition.answer .. " -> " .. final_exit_action .. "\n");
        break;
    end
end

-- Play exit file if the final exit action is the default exit action
if session:ready() and exit_file ~= nil and string.len(exit_file) > 0 and final_exit_action == exit_action then
    session:streamFile(recordings_dir .. exit_file);
end

-- Transfer to exit_action
if session:ready() and final_exit_action ~= nil and string.len(final_exit_action) > 0 then
    local exit_action_app, exit_action_params = split_first(final_exit_action, ":", true);
    session:execute(exit_action_app, exit_action_params);
end