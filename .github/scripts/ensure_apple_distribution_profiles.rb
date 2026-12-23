require "base64"
require "fileutils"
require "json"
require "net/http"
require "openssl"
require "uri"

def encoded(value)
  Base64.urlsafe_encode64(value, padding: false)
end

def api_token
  key_id = ENV.fetch("APP_STORE_CONNECT_KEY_ID")
  issuer_id = ENV.fetch("APP_STORE_CONNECT_ISSUER_ID")
  key = OpenSSL::PKey::EC.new(File.read(ENV.fetch("APP_STORE_CONNECT_KEY_PATH")))
  now = Time.now.to_i
  header = encoded(JSON.generate({ alg: "ES256", kid: key_id, typ: "JWT" }))
  payload = encoded(JSON.generate({ iss: issuer_id, iat: now, exp: now + 600, aud: "appstoreconnect-v1" }))
  unsigned = "#{header}.#{payload}"
  sequence = OpenSSL::ASN1.decode(key.dsa_sign_asn1(OpenSSL::Digest::SHA256.digest(unsigned))).value
  signature = sequence.map { |integer| integer.value.to_s(16).rjust(64, "0") }.join
  "#{unsigned}.#{encoded([signature].pack("H*"))}"
end

def request(method, path, body = nil)
  uri = URI("https://api.appstoreconnect.apple.com#{path}")
  http_request = method == :get ? Net::HTTP::Get.new(uri) : Net::HTTP::Post.new(uri)
  http_request["Authorization"] = "Bearer #{api_token}"
  if body
    http_request["Content-Type"] = "application/json"
    http_request.body = JSON.generate(body)
  end
  response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true) { |http| http.request(http_request) }
  return JSON.parse(response.body) if response.code.to_i.between?(200, 299)

  raise "App Store Connect API #{response.code}: #{response.body}"
end

def collection(path)
  request(:get, path).fetch("data")
end

def matching_certificate
  expected_sha1 = ENV.fetch("APPLE_DISTRIBUTION_CERTIFICATE_SHA1").delete(":").upcase
  certificates = collection("/v1/certificates?filter[certificateType]=DISTRIBUTION&limit=200")
  match = certificates.find do |item|
    content = Base64.decode64(item.dig("attributes", "certificateContent").to_s)
    next false if content.empty?

    OpenSSL::Digest::SHA1.hexdigest(OpenSSL::X509::Certificate.new(content).to_der).upcase == expected_sha1
  rescue OpenSSL::X509::CertificateError
    false
  end
  raise "Zaimportowany certyfikat Apple Distribution nie jest dostępny przez App Store Connect API" unless match

  match
end

def bundle_resource(identifier)
  query = URI.encode_www_form("filter[identifier]" => identifier, "limit" => "10")
  matches = collection("/v1/bundleIds?#{query}").select do |item|
    item.dig("attributes", "identifier") == identifier
  end
  raise "Nie znaleziono identyfikatora pakietu #{identifier}" if matches.empty?

  matches.first
end

def profile_uses_certificate?(profile_id, certificate_id)
  collection("/v1/profiles/#{profile_id}/certificates?limit=200").any? { |item| item.fetch("id") == certificate_id }
end

def ensure_profile(identifier:, profile_type:, label:, certificate:)
  bundle = bundle_resource(identifier)
  profiles = collection("/v1/bundleIds/#{bundle.fetch("id")}/profiles?limit=200")
  profile = profiles.find do |item|
    attributes = item.fetch("attributes")
    attributes["profileState"] == "ACTIVE" &&
      attributes["profileType"] == profile_type &&
      attributes["name"].to_s.start_with?("Proactiview CI #{label}") &&
      profile_uses_certificate?(item.fetch("id"), certificate.fetch("id"))
  end

  unless profile
    name = "Proactiview CI #{label} #{certificate.fetch("id")[0, 8]}"
    profile = request(:post, "/v1/profiles", {
      data: {
        type: "profiles",
        attributes: { name: name, profileType: profile_type },
        relationships: {
          bundleId: { data: { type: "bundleIds", id: bundle.fetch("id") } },
          certificates: { data: [{ type: "certificates", id: certificate.fetch("id") }] }
        }
      }
    }).fetch("data")
    puts "Utworzono profil #{name}."
  end

  profile = request(:get, "/v1/profiles/#{profile.fetch("id")}").fetch("data")
  attributes = profile.fetch("attributes")
  content = Base64.decode64(attributes.fetch("profileContent"))
  extension = profile_type.start_with?("MAC_") ? "provisionprofile" : "mobileprovision"
  directory = File.expand_path("~/Library/Developer/Xcode/UserData/Provisioning Profiles")
  FileUtils.mkdir_p(directory)
  File.binwrite(File.join(directory, "#{attributes.fetch("uuid")}.#{extension}"), content)
  attributes.fetch("name")
end

certificate = matching_certificate
profiles = {
  "ios_app_profile_name" => ensure_profile(
    identifier: "pl.proactivelive.app",
    profile_type: "IOS_APP_STORE",
    label: "iOS App Store",
    certificate: certificate
  ),
  "ios_widget_profile_name" => ensure_profile(
    identifier: "pl.proactivelive.app.widget",
    profile_type: "IOS_APP_STORE",
    label: "iOS Widget App Store",
    certificate: certificate
  ),
  "mac_app_profile_name" => ensure_profile(
    identifier: "pl.proactivelive.app",
    profile_type: "MAC_APP_STORE",
    label: "macOS App Store",
    certificate: certificate
  )
}

File.open(ENV.fetch("GITHUB_OUTPUT"), "a") do |file|
  profiles.each { |key, value| file.puts("#{key}=#{value}") }
end
puts "Profile dystrybucyjne Apple są gotowe."
