<?php
/*
 * FusionPBX - inline recording upload
 * Licensed under the Mozilla Public License 1.1.
 */

require_once dirname(__DIR__, 2)."/resources/require.php";
require_once "resources/check_auth.php";

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');

$language = new text;
$recording_text = $language->get(null, 'app/recordings');

function recording_upload_response($status, $data) {
	http_response_code($status);
	echo json_encode($data, JSON_INVALID_UTF8_SUBSTITUTE);
	exit;
}

function recording_upload_error($status, $key, $detail = '') {
	global $recording_text;
	if ($detail !== '') {
		error_log('Inline recording upload: '.$detail);
	}
	recording_upload_response($status, ['error' => $recording_text[$key] ?? $recording_text['message-failed']]);
}

$domain_uuid = $_SESSION['domain_uuid'] ?? '';
$domain_name = $_SESSION['domain_name'] ?? '';
$method = $_SERVER['REQUEST_METHOD'];
if (empty($_SESSION['authorized']) || !permission_exists('recording_upload') ||
	$domain_uuid === '' || $domain_name === '') {
	recording_upload_error(403, 'message-inline_upload_permission');
}

// PHP discards both superglobals if a multipart request exceeds post_max_size.
// Report that before checking the domain UUID or CSRF token from the POST.
if ($method === 'POST' && (int)($_SERVER['CONTENT_LENGTH'] ?? 0) > 0 &&
	empty($_POST) && empty($_FILES)) {
	recording_upload_error(413, 'message-inline_upload_size');
}

$requested_domain = $method === 'GET' ? ($_GET['domain_uuid'] ?? '') : ($_POST['domain_uuid'] ?? '');
if ($requested_domain !== $domain_uuid) {
	recording_upload_error(403, 'message-inline_upload_permission');
}

//Use the same token key for both requests, scoped to the current domain.
$token = new token;
$token_key = 'recordinginlineupload'.str_replace('-', '', $domain_uuid);
if ($method === 'GET') {
	recording_upload_response(200, ['token' => $token->create($token_key)]);
}
if ($method !== 'POST') {
	recording_upload_error(405, 'message-inline_upload_failed');
}
if (!$token->validate($token_key)) {
	recording_upload_error(403, 'message-inline_upload_session');
}

$file = $_FILES['file'] ?? null;
if (in_array($file['error'] ?? null, [UPLOAD_ERR_INI_SIZE, UPLOAD_ERR_FORM_SIZE], true)) {
	recording_upload_error(413, 'message-inline_upload_size');
}
if (!is_array($file) || ($file['error'] ?? null) !== UPLOAD_ERR_OK ||
	!is_string($file['tmp_name'] ?? null) || !is_string($file['name'] ?? null) ||
	!is_uploaded_file($file['tmp_name']) || filesize($file['tmp_name']) === 0) {
	recording_upload_error(400, 'message-inline_upload_file');
}

//Validate the file on the server, not only the browser.
// Strip the client path using byte-safe separators; basename/pathinfo are
// locale-sensitive and can lose leading multibyte characters on a C locale.
$original_name = switch_recordings::filename_from_path($file['name']);
if (!preg_match('//u', $original_name)) {
	recording_upload_error(400, 'message-inline_upload_file');
}
$dot = strrpos($original_name, '.');
$extension = $dot === false ? '' : strtolower(substr($original_name, $dot + 1));
$allowed = [
	'wav' => ['audio/wav', 'audio/x-wav', 'audio/vnd.wave', 'audio/wave'],
	'mp3' => ['audio/mpeg', 'audio/mp3', 'audio/x-mp3'],
	'ogg' => ['audio/ogg', 'application/ogg', 'audio/x-ogg'],
];
$mime = (new finfo(FILEINFO_MIME_TYPE))->file($file['tmp_name']);
if (!isset($allowed[$extension]) || !in_array($mime, $allowed[$extension], true)) {
	recording_upload_response(415, ['error' => $recording_text['message-unsupported_file_type'].' (WAV, MP3, OGG)']);
}

// Keep letters, combining marks (e.g. Hebrew niqqud), and numbers in every
// script. Replace punctuation and whitespace so the filename is safe in
// FreeSWITCH paths, dialplan expressions, HTML and URLs.
$stem = trim(preg_replace('/[^\p{L}\p{M}\p{N}-]+/u', '-', substr($original_name, 0, $dot)), '-');
if (!preg_match('/[\p{L}\p{N}]/u', $stem)) {
	$stem = trim(preg_replace('/[^\p{L}\p{M}\p{N}-]+/u', '-', $recording_text['label-recording']), '-');
}
$stem = $stem !== '' ? $stem : 'recording';
// The filesystem limit is in bytes. Never leave a partial UTF-8 character
// at the truncation boundary; allow room for the suffix and extension.
$stem = substr($stem, 0, 180);
while (!preg_match('//u', $stem)) {
	$stem = substr($stem, 0, -1);
}
$stem = rtrim($stem, '-');
$settings = new settings(['domain_uuid' => $domain_uuid, 'user_uuid' => $_SESSION['user_uuid']]);
$root = $settings->get('switch', 'recordings');
if (empty($root)) {
	recording_upload_error(500, 'message-inline_upload_failed', 'The recordings directory is not configured.');
}
$directory = rtrim($root, '/').'/'.$domain_name;
if (!is_dir($directory) && !@mkdir($directory, 0770, false) && !is_dir($directory)) {
	recording_upload_error(500, 'message-inline_upload_failed', 'Unable to create the recordings directory.');
}

//Never overwrite an existing recording, including one stored only in the database.
$filename = $stem.'.'.$extension;
$reserved = false;
for ($i = 0; $i < 100; $i++) {
	if ($i > 0) {
		$filename = $stem.'-'.$i.'.'.$extension;
	}
	$exists = $database->select(
		"select recording_uuid from v_recordings where domain_uuid = :domain_uuid and recording_filename = :filename",
		['domain_uuid' => $domain_uuid, 'filename' => $filename], 'column'
	);
	if ($exists) {
		continue;
	}
	$path = $directory.'/'.$filename;
	$handle = @fopen($path, 'x');
	if ($handle !== false) {
		fclose($handle);
		$reserved = true;
		break;
	}
}
if (!$reserved) {
	recording_upload_error(409, 'message-inline_upload_name');
}
if (!move_uploaded_file($file['tmp_name'], $path)) {
	@unlink($path);
	recording_upload_error(500, 'message-inline_upload_failed', 'Unable to save the uploaded file.');
}

// Retain the user's letter case and script in the display name.
$name = str_replace('-', ' ', substr($filename, 0, -(strlen($extension) + 1)));
$recording_uuid = uuid();
$array['recordings'][0] = [
	'domain_uuid' => $domain_uuid,
	'recording_uuid' => $recording_uuid,
	'recording_filename' => $filename,
	'recording_name' => $name,
	'recording_description' => $original_name,
];
$base64_storage = $settings->get('recordings', 'storage_type') === 'base64';
if ($base64_storage) {
	$contents = file_get_contents($path);
	if ($contents === false) {
		@unlink($path);
		recording_upload_error(500, 'message-inline_upload_failed', 'Unable to read the uploaded recording.');
	}
	$array['recordings'][0]['recording_base64'] = base64_encode($contents);
	unset($contents);
}

//The normal recordings upload grants temporary recording_add permission when
//registering the file. Follow the same convention, but insert before returning.
$temporary = !permission_exists('recording_add');
$p = permissions::new();
if ($temporary) {
	$p->add('recording_add', 'temp');
}
try {
	$database->save($array);
} catch (Throwable $e) {
	error_log('Inline recording upload: '.$e->getMessage());
} finally {
	if ($temporary) {
		$p->delete('recording_add', 'temp');
	}
}
// Verify the committed record; database::save returns a message array and
// may return false if transaction logging fails after the actual commit.
$saved_uuid = $database->select(
	"select recording_uuid from v_recordings where domain_uuid = :domain_uuid and recording_uuid = :recording_uuid",
	['domain_uuid' => $domain_uuid, 'recording_uuid' => $recording_uuid], 'column'
);
if ($saved_uuid !== $recording_uuid) {
	@unlink($path);
	recording_upload_error(500, 'message-inline_upload_failed', 'Unable to register the recording.');
}
unset($_SESSION['destinations']['array']);
recording_upload_response(201, [
	'recording_uuid' => $recording_uuid,
	'filename' => $filename,
	'name' => $name,
	'path' => $path,
	'phrase' => $base64_storage ? '${lua streamfile.lua '.$filename.'}' : $path,
]);
