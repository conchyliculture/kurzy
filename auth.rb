# Authentication helpers.
module KurzyAuth
  class MissingPasswordError < StandardError
  end

  def self.check_password_present!(password)
    return if password.is_a?(String) && !password.empty?

    raise MissingPasswordError, 'Please set admin_password in the config file'
  end
end
