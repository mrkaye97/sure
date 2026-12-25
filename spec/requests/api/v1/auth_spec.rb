# frozen_string_literal: true

require 'swagger_helper'

RSpec.describe 'API V1 Auth', type: :request do
  let(:password) { 'Docs-Pass1!' }
  let(:device) do
    {
      device_id: 'rswag-docs-device',
      device_name: 'Docs iPhone',
      device_type: 'ios',
      os_version: '17.0',
      app_version: '1.0.0'
    }
  end
  let(:family) { Family.create!(name: 'Auth Docs Family', currency: 'USD', date_format: '%m-%d-%Y') }
  let(:user) do
    family.users.create!(
      email: 'auth-docs-user@example.com',
      password: password,
      password_confirmation: password,
      first_name: 'Auth',
      last_name: 'Docs',
      role: 'admin'
    )
  end

  # The memoized mobile OAuth application would point at a row rolled back by an earlier example.
  before { MobileDevice.instance_variable_set(:@shared_oauth_application, nil) }

  def api_key_with_scope(scope)
    key = ApiKey.generate_secure_key
    ApiKey.create!(user: user, name: "API Docs Key (#{scope})", key: key, scopes: [ scope ], source: 'web')
  end

  path '/api/v1/auth/signup' do
    post 'Sign up a new user' do
      tags 'Auth'
      consumes 'application/json'
      produces 'application/json'
      description 'Creates a new user and family. The first user on a fresh instance is assigned ' \
                  'the super_admin role; later family creators are assigned an admin role.'
      parameter name: :body, in: :body, required: true, schema: {
        type: :object,
        properties: {
          user: {
            type: :object,
            properties: {
              email: { type: :string, format: :email, description: 'User email address' },
              password: { type: :string, description: 'Password (min 8 chars, max 72 bytes, mixed case, number, special char)' },
              first_name: { type: :string },
              last_name: { type: :string }
            },
            required: %w[email password]
          },
          device: {
            type: :object,
            properties: {
              device_id: { type: :string, description: 'Unique device identifier' },
              device_name: { type: :string, description: 'Human-readable device name' },
              device_type: { type: :string, description: 'Device type (e.g. ios, android)' },
              os_version: { type: :string },
              app_version: { type: :string }
            },
            required: %w[device_id device_name device_type os_version app_version]
          },
          invite_code: { type: :string, nullable: true, description: 'Invite code (required when invites are enforced)' }
        },
        required: %w[user device]
      }

      response '201', 'user created' do
        schema type: :object,
               properties: {
                 access_token: { type: :string },
                 refresh_token: { type: :string },
                 token_type: { type: :string },
                 expires_in: { type: :integer },
                 created_at: { type: :integer },
                 user: {
                   type: :object,
                   properties: {
                     id: { type: :string, format: :uuid },
                     email: { type: :string },
                     first_name: { type: :string },
                     last_name: { type: :string }
                   }
                 }
               }

        let(:body) { { user: { email: 'new-docs-user@example.com', password: password, first_name: 'Docs', last_name: 'User' }, device: device } }

        run_test!
      end

      response '422', 'validation error' do
        schema oneOf: [
          {
            type: :object,
            required: %w[errors],
            properties: { errors: { type: :array, items: { type: :string } } }
          },
          { '$ref' => '#/components/schemas/ErrorResponse' }
        ]

        let(:body) { { user: { email: 'new-docs-user@example.com', password: 'short' }, device: device } }

        run_test!
      end

      response '403', 'registration refused: the instance is closed to new registrations, or an invite code is required or invalid' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:body) { { user: { email: 'new-docs-user@example.com', password: password }, device: device } }

        before { allow(Setting).to receive(:onboarding_state).and_return('closed') }

        run_test!
      end

      response '400', 'bad request: the user payload is missing, or device information is missing or invalid' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        run_test!
      end
    end
  end

  path '/api/v1/auth/login' do
    post 'Log in with email and password' do
      tags 'Auth'
      consumes 'application/json'
      produces 'application/json'
      parameter name: :body, in: :body, required: true, schema: {
        type: :object,
        properties: {
          email: { type: :string, format: :email },
          password: { type: :string },
          device: {
            type: :object,
            properties: {
              device_id: { type: :string },
              device_name: { type: :string },
              device_type: { type: :string },
              os_version: { type: :string },
              app_version: { type: :string }
            },
            required: %w[device_id device_name device_type os_version app_version]
          }
        },
        required: %w[email password device]
      }

      response '200', 'login successful' do
        schema type: :object,
               properties: {
                 access_token: { type: :string },
                 refresh_token: { type: :string },
                 token_type: { type: :string },
                 expires_in: { type: :integer },
                 created_at: { type: :integer },
                 user: {
                   type: :object,
                   properties: {
                     id: { type: :string, format: :uuid },
                     email: { type: :string },
                     first_name: { type: :string },
                     last_name: { type: :string }
                   }
                 }
               }

        let(:body) { { email: user.email, password: password, device: device } }

        run_test!
      end

      response '401', 'invalid credentials, or account deactivated' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        run_test!
      end
    end
  end

  path '/api/v1/auth/refresh' do
    post 'Refresh an access token' do
      tags 'Auth'
      consumes 'application/json'
      produces 'application/json'
      parameter name: :body, in: :body, required: true, schema: {
        type: :object,
        properties: {
          refresh_token: { type: :string, description: 'The refresh token from a previous login or refresh' },
          device: {
            type: :object,
            properties: {
              device_id: { type: :string }
            },
            required: %w[device_id]
          }
        },
        required: %w[refresh_token device]
      }

      response '200', 'token refreshed' do
        schema type: :object,
               properties: {
                 access_token: { type: :string },
                 refresh_token: { type: :string },
                 token_type: { type: :string },
                 expires_in: { type: :integer },
                 created_at: { type: :integer }
               }

        let(:body) do
          tokens = MobileDevice.upsert_device!(user, device).issue_token!
          { refresh_token: tokens[:refresh_token], device: { device_id: device[:device_id] } }
        end

        run_test!
      end

      response '401', 'invalid or revoked refresh token, or account deactivated' do
        schema '$ref' => '#/components/schemas/ErrorResponse'

        let(:body) { { refresh_token: 'rswag-revoked-token', device: { device_id: device[:device_id] } } }

        run_test!
      end

      response '400', 'missing refresh token' do
        schema '$ref' => '#/components/schemas/ErrorResponse'
        run_test!
      end
    end
  end
end
