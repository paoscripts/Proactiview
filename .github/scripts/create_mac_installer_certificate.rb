require "base64"
require "json"
require "net/http"
require "openssl"
require "uri"

def encoded(value) = Base64.urlsafe_encode64(value, padding: false)
def token
  key = OpenSSL::PKey::EC.new(File.read(ENV.fetch("APP_STORE_CONNECT_KEY_PATH")))
  now = Time.now.to_i
  header = encoded(JSON.generate(alg: "ES256", kid: ENV.fetch("APP_STORE_CONNECT_KEY_ID"), typ: "JWT"))
  payload = encoded(JSON.generate(iss: ENV.fetch("APP_STORE_CONNECT_ISSUER_ID"), iat: now, exp: now + 600, aud: "appstoreconnect-v1"))
  unsigned = "#{header}.#{payload}"
  parts = OpenSSL::ASN1.decode(key.dsa_sign_asn1(OpenSSL::Digest::SHA256.digest(unsigned))).value
  "#{unsigned}.#{encoded([parts.map { |i| i.value.to_s(16).rjust(64, "0") }.join].pack("H*"))}"
end

private_key = OpenSSL::PKey::RSA.new(2048)
request = OpenSSL::X509::Request.new
request.version = 0
request.subject = OpenSSL::X509::Name.parse("/CN=Proactiview CI Mac Installer")
request.public_key = private_key.public_key
request.sign(private_key, OpenSSL::Digest::SHA256.new)

uri = URI("https://api.appstoreconnect.apple.com/v1/certificates")
http_request = Net::HTTP::Post.new(uri)
http_request["Authorization"] = "Bearer #{token}"
http_request["Content-Type"] = "application/json"
http_request.body = JSON.generate(data: {
  type: "certificates",
  attributes: { certificateType: "MAC_INSTALLER_DISTRIBUTION", csrContent: request.to_pem }
})
response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true) { |http| http.request(http_request) }
raise "App Store Connect API #{response.code}: #{response.body}" unless response.code.to_i.between?(200, 299)

content = JSON.parse(response.body).dig("data", "attributes", "certificateContent")
certificate = OpenSSL::X509::Certificate.new(Base64.decode64(content))
pkcs12 = OpenSSL::PKCS12.create(ENV.fetch("CERTIFICATE_PASSWORD"), "Proactiview CI Mac Installer", private_key, certificate)
File.binwrite(ENV.fetch("CERTIFICATE_PATH"), pkcs12.to_der)
puts "Utworzono certyfikat Mac Installer Distribution."
