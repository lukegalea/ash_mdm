# SPDX-FileCopyrightText: 2026 Luke Galea
#
# SPDX-License-Identifier: MIT

defmodule AshMdm.Digest do
  @moduledoc """
  A keyed digest of one value: lowercase hex HMAC-SHA256 of the value after
  normalisation, under a secret the host supplies. The mapping operator
  `digest` (`AshMdm.Mapping.Evaluator`) is this function; a host computing a
  digest outside a mapping, for a blocking key say, calls it too, so the two
  compare equal.

  The contract (normalisations, blank handling, refusals) is implemented
  once, by `AshDiscreteBusinessEvents.Mappings.Digest`, and this module
  delegates to it: a digest computed here compares equal with one the
  landing package wrote into an event, under the same secret. Normalisations
  are named by string here, as a mapping's JSON stores them
  (`normalizations/0`):

    * `"email"`: trimmed, then lowercased;
    * `"phone"`: E.164 (`"+<digits>"`). An extension is dropped, a value with
      no digits has no digest, and a number written without `+` is completed
      with `config :ash_discrete_business_events, :default_country_code` or
      refused when none is set. Unreadable numbers are refused, with a
      message that never repeats the value;
    * `"none"`: unchanged.

  A `nil` input, or one that is blank once normalised, digests to `nil`: an
  absent value has no digest, and two absent values never compare equal.

  The secret is a `{module, function, args}` the host names. It is called
  every time a digest is computed and never kept, so a rotated secret takes
  effect at once. It must return a binary of at least 32 bytes; anything else
  is an error, never a silent unkeyed hash. An unkeyed hash of an email or a
  phone number can be reversed by guessing; a keyed one cannot without the
  secret. Rotating the secret changes every digest.

  `hex/3` takes the secret as an argument. `hex/2` reads the configured one:
  `config :ash_discrete_business_events, :digest_secret`, the key both
  packages share, or else `config :ash_mdm, :digest_secret`, which hosts set
  before the two packages shared one. Setting both to different values is an
  error, because the two packages' digests would then never compare equal.
  """

  alias AshDiscreteBusinessEvents.Mappings.Digest, as: Contract

  @type secret :: {module(), atom(), list()}

  @doc "The closed set of normalisations, as stored in a mapping's JSON."
  @spec normalizations() :: [String.t()]
  def normalizations, do: Enum.map(Contract.normalizations(), &Atom.to_string/1)

  @doc """
  Digests `value` under `normalize` with the secret `{module, function, args}`
  returns.

  The secret is resolved first, even for a value with no digest, so a missing
  or short secret fails on the first run rather than on the first row that
  has data.

      iex> secret = {String, :duplicate, ["k", 32]}
      iex> AshMdm.Digest.hex("  Jane.Doe@Example.COM ", "email", secret)
      {:ok, "a7a5e5854a251683ffa032c41afbb970213105c294c3349b502d56ea32d89a42"}
      iex> AshMdm.Digest.hex("   ", "email", secret)
      {:ok, nil}
      iex> AshMdm.Digest.hex(nil, "email", {String, :duplicate, ["k", 31]})
      {:error, :digest_secret_too_short}
  """
  @spec hex(term(), String.t() | atom(), secret() | nil) ::
          {:ok, String.t() | nil} | {:error, term()}
  def hex(value, normalize, secret) do
    with {:ok, normalize} <- normalization(normalize),
         {:ok, key} <- secret(secret),
         {:ok, normalized} <- Contract.normalize(value, normalize) do
      {:ok, normalized && hmac(key, normalized)}
    end
  end

  @doc """
  Digests `value` under `normalize` with the configured secret.

  With `config :ash_discrete_business_events, :digest_secret` set, this is
  the landing package's digest; with only `config :ash_mdm, :digest_secret`
  set, it is `hex/3` under that secret. Neither set is
  `{:error, :no_digest_secret}`; both set to different values is
  `{:error, :conflicting_digest_secrets}`.
  """
  @spec hex(term(), String.t() | atom()) :: {:ok, String.t() | nil} | {:error, term()}
  def hex(value, normalize) do
    shared = Application.get_env(:ash_discrete_business_events, :digest_secret)
    own = Application.get_env(:ash_mdm, :digest_secret)

    cond do
      is_nil(shared) ->
        hex(value, normalize, own)

      is_nil(own) or own == shared ->
        with {:ok, normalize} <- normalization(normalize), do: Contract.digest(value, normalize)

      true ->
        {:error, :conflicting_digest_secrets}
    end
  end

  @doc """
  The normalised value `hex/3` keys, `nil` when there is nothing to digest.

      iex> AshMdm.Digest.normalize("+1 (555) 010-0199", "phone")
      {:ok, "+15550100199"}
      iex> AshMdm.Digest.normalize("+1 555.010.0199 ext. 2", "phone")
      {:ok, "+15550100199"}
  """
  @spec normalize(term(), String.t() | atom()) :: {:ok, String.t() | nil} | {:error, term()}
  def normalize(value, normalize) do
    with {:ok, normalize} <- normalization(normalize), do: Contract.normalize(value, normalize)
  end

  defp normalization(normalize) when is_binary(normalize) do
    case Enum.find(Contract.normalizations(), &(Atom.to_string(&1) == normalize)) do
      nil -> {:error, {:unknown_normalization, normalize}}
      known -> {:ok, known}
    end
  end

  defp normalization(normalize) when is_atom(normalize) and not is_nil(normalize),
    do: normalization(Atom.to_string(normalize))

  defp normalization(other), do: {:error, {:unknown_normalization, other}}

  defp secret({module, function, args})
       when is_atom(module) and is_atom(function) and is_list(args) do
    min_bytes = Contract.min_secret_bytes()

    case apply(module, function, args) do
      key when is_binary(key) and byte_size(key) >= min_bytes -> {:ok, key}
      key when is_binary(key) -> {:error, :digest_secret_too_short}
      _other -> {:error, :digest_secret_not_a_binary}
    end
  end

  defp secret(nil), do: {:error, :no_digest_secret}
  defp secret(_other), do: {:error, :bad_digest_secret}

  # The landing package keys only under its configured secret, so a secret
  # passed in is applied here, by the contract's own definition.
  defp hmac(key, normalized),
    do: :hmac |> :crypto.mac(:sha256, key, normalized) |> Base.encode16(case: :lower)
end
