require "./client"
require "../proxy"
require "../../codegen/cache_dir"

module Iyi::Mod::SumDB
  # Verify a new fact against the signed log before iyi.sum can contain it.
  module Transport
    def self.verify(path : String, version : String, hash : String, manifest : Bool) : Nil
      return if Proxy.private?(path, "IYI_NOSUMDB")
      setting = ENV["IYI_SUMDB"]? || "off"
      return if setting == "off"
      parts = setting.split
      unless parts.size.in?(1, 2)
        raise ModError.new("IYI_SUMDB takes a verifier key and optional URL, or off")
      end
      key = Verifier.new(parts[0])
      unless key.name.each_char.all? { |c| c.ascii_letter? || c.ascii_number? || c.in?('.', '-') } &&
             !key.name.empty? && !key.name.starts_with?('.') && !key.name.ends_with?('.')
        raise ModError.new("IYI_SUMDB verifier name must be a hostname")
      end
      base = parts[1]? || "https://#{key.name}"
      base = base.rstrip('/')
      cache_path = Iyi::CacheDir.instance.join("sumdb/#{key.name}/latest")
      keys = [key]
      client = Client.new(Cache.new(cache_path, keys, key.name), keys, key.name)
      escaped = Proxy.escape(path)
      response = String.new(Proxy.fetch("#{base}/lookup/#{escaped}@#{Proxy.escape(version)}", Proxy::DEFAULT_LIMIT))
      client.verify_lookup(response, path, version, hash, manifest) do |tile|
        Proxy.fetch("#{base}/#{tile}", Proxy::DEFAULT_LIMIT)
      end
      nil
    rescue ex : Error | Proxy::Failure
      raise ModError.new("SECURITY: checksum database verification failed for #{path} #{version}: #{ex.message}. " \
                         "To exclude a private module, set IYI_NOSUMDB")
    end
  end
end
